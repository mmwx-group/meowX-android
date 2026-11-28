import 'dart:async';

import 'package:collection/collection.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../panel/mesh.dart';
import 'tailscale_status.dart';

/// 喵窝设备中继的路径上报与显示（主控接口稿 MEOWX_MESH_PEER_RELAY_API，各端共用规则见 MeowX 仓库
/// Design/mesh-peer-relay.md §2）。这里只放纯逻辑，时机与依赖由 [MeshPathReporter] 的构造参数注入（方便单测），
/// App 里由 mesh.dart 组装。

/// 本机内核里到这个对端走哪条路（§2.2，按顺序取第一个成立的）：经设备中继 > 直连 > 经中继服务器；都没有 = null（不报）。
({String path, String key, String value})? meshLocalPath(TsPeer p) {
  if (p.peerRelay.isNotEmpty) return (path: MeshPathKind.peerRelay, key: 'peer_relay', value: p.peerRelay);
  if (p.curAddr.isNotEmpty) return (path: MeshPathKind.direct, key: 'endpoint', value: p.curAddr);
  if (p.relay.isNotEmpty) return (path: MeshPathKind.derp, key: 'derp_region', value: p.relay);
  return null;
}

/// 对端的喵窝 IPv4（主控按它认设备 / 服务器）
String? meshPeerIPv4(TsPeer p) => p.addresses.firstWhereOrNull((a) => !a.contains(':'));

/// 内核给的 `ip:port:vni:N` 去掉 VNI，对主控 links 的 `via_addr`（`ip:port`）
String meshRelayAddr(String peerRelay) {
  final i = peerRelay.indexOf(':vni:');
  return i < 0 ? peerRelay : peerRelay.substring(0, i);
}

/// 一轮上报的内容：近 5 分钟有活动（最近握手在 5 分钟内，或收发字节和 [baseline] 里上次上报时不一样）、有路径的对端。
/// [baseline]：上次成功上报时各对端（按 IPv4）的收发字节之和；会话重建时计数从 0 开始，变小也算有活动。
List<Map<String, dynamic>> meshPathReportPeers(TsStatus status, Map<String, int> baseline, DateTime now) => [
  for (final p in status.peers)
    if ((meshPeerIPv4(p), meshLocalPath(p)) case (final ip?, final path?))
      if (_activeSince(p, baseline[ip], now))
        {
          'ip': ip,
          'path': path.path,
          path.key: path.value,
          'rx_bytes': ?p.rxBytes,
          'tx_bytes': ?p.txBytes,
          'last_handshake': ?p.lastHandshake?.toUtc().toIso8601String(),
        },
];

bool _activeSince(TsPeer p, int? before, DateTime now) {
  final hs = p.lastHandshake;
  if (hs != null && now.difference(hs) < const Duration(minutes: 5)) return true;
  final total = (p.rxBytes ?? 0) + (p.txBytes ?? 0);
  return before != null && total != before;
}

/// 各对端此刻的收发字节之和（下一轮判断「有没有增长」的基线）
Map<String, int> meshTrafficBaseline(TsStatus status) => {
  for (final p in status.peers)
    if (meshPeerIPv4(p) case final ip? when p.rxBytes != null || p.txBytes != null) ip: (p.rxBytes ?? 0) + (p.txBytes ?? 0),
};

/// 每个有路径的对端「走哪条路 + 中继地址 / 区域」（直连不看端口变化），判断路径变没变用
Map<String, String> meshPathSignature(TsStatus status) => {
  for (final p in status.peers)
    if ((meshPeerIPv4(p), meshLocalPath(p)) case (final ip?, final path?))
      ip: path.path == MeshPathKind.direct ? path.path : '${path.path} ${path.path == MeshPathKind.peerRelay ? meshRelayAddr(path.value) : path.value}',
};

/// 路径变了：同一个对端换了路，或者新出现一个有路径的对端（对端闲下来、路径消失不算）
bool meshPathChanged(Map<String, String> before, Map<String, String> now) =>
    now.entries.any((e) => before[e.key] != e.value);

/// 上报器（§2.3）：喵窝开着、代理在跑、主控支持设备中继（status 有 `device_relay`）时
/// - 每 [interval]（60 秒）报一次；
/// - 每 [sample] 看一次内核状态，路径变了等 [debounce]（5 秒）补报，两次上报至少隔 5 秒；
/// - 回到前台（[onForeground]）、换网之后补报。
/// 没有活动对端时只在「从有到无」那一次报一份空列表，之后不发；出错不重试、不积压，下一轮报新状态；
/// 429 跳过这一轮；404（主控还没有这个接口）本次运行 1 小时内不再报。
class MeshPathReporter {
  MeshPathReporter({
    required this.enabled,
    required this.status,
    required this.deviceId,
    required this.send,
    required this.connectivity,
    required this.log,
    this.interval = const Duration(seconds: 60),
    this.sample = const Duration(seconds: 5),
    this.debounce = const Duration(seconds: 5),
    this.connectivityDebounce = const Duration(seconds: 3),
    this.minGap = const Duration(seconds: 5),
    this.unsupportedFor = const Duration(hours: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// 现在该不该报（喵窝开着、代理在跑、登录着、主控支持）
  final bool Function() enabled;

  /// 内核里喵窝节点的状态
  final Future<TsStatus?> Function() status;

  /// 本机在主控设备列表里的编号（拿不到时用内核 self.id）
  final int? Function() deviceId;
  final Future<void> Function(int deviceId, List<Map<String, dynamic>> peers) send;
  final Stream<List<ConnectivityResult>> Function() connectivity;
  final void Function(String) log;
  final Duration interval;
  final Duration sample;
  final Duration debounce;
  final Duration connectivityDebounce;
  final DateTime Function() _now;

  /// 两次上报的最小间隔（主控每台设备每 5 秒最多一次）
  final Duration minGap;

  /// 主控回 404 后多久再试
  final Duration unsupportedFor;

  Timer? _round;
  Timer? _sampler;
  Timer? _pending;
  Timer? _connDebounce;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  Set<ConnectivityResult>? _lastConn;
  DateTime? _lastAttempt;
  DateTime? _unsupportedUntil;
  bool _reporting = false;

  /// 上次成功上报的是不是非空列表（决定「从有到无」时发不发空列表）
  bool _lastNonEmpty = false;
  Map<String, int> _baseline = const {};

  /// 上次尝试上报时的路径（失败也记下，免得每次采样都当作变化补报）
  Map<String, String> _signature = const {};

  bool get isWatching => _round != null;
  @visibleForTesting
  bool get lastNonEmpty => _lastNonEmpty;

  /// 开关 / 运行状态 / 主控支持情况变了（以及启动时）调：能报就起定时器与网络监听并马上报一次，否则停掉。
  void sync() {
    if (!enabled()) {
      stop();
      return;
    }
    if (isWatching) return;
    _round = Timer.periodic(interval, (_) => unawaited(report()));
    _sampler = Timer.periodic(sample, (_) => unawaited(_sampleOnce()));
    _connSub ??= connectivity().listen((results) {
      final set = results.toSet();
      if (_lastConn != null && setEquals(set, _lastConn)) return;
      final first = _lastConn == null;
      _lastConn = set;
      if (first || results.isEmpty || results.every((r) => r == ConnectivityResult.none)) return;
      _connDebounce?.cancel();
      _connDebounce = Timer(connectivityDebounce, () => unawaited(report()));
    });
    unawaited(report());
  }

  /// 回到前台：补报一次（同样受 5 秒间隔限制）
  void onForeground() {
    if (isWatching) unawaited(report());
  }

  Future<void> _sampleOnce() async {
    if (!enabled() || _pending != null) return;
    final st = await status();
    if (st == null || !st.running) return;
    if (!meshPathChanged(_signature, meshPathSignature(st))) return;
    // 防抖：变化后等 [debounce]，并且离上次上报至少 [minGap]
    final last = _lastAttempt;
    var wait = debounce;
    if (last != null) {
      final gap = minGap - _now().difference(last);
      if (gap > wait) wait = gap;
    }
    _pending = Timer(wait, () {
      _pending = null;
      unawaited(report());
    });
  }

  /// 报一轮（在飞时跳过：下一轮会报新状态）
  Future<void> report() async {
    if (_reporting || !enabled()) return;
    final now = _now();
    final until = _unsupportedUntil;
    if (until != null && now.isBefore(until)) return;
    final last = _lastAttempt;
    if (last != null && now.difference(last) < minGap) return;
    _reporting = true;
    try {
      final st = await status();
      if (st == null || !st.running) return;
      final id = deviceId() ?? st.self?.id;
      if (id == null) return;
      final peers = meshPathReportPeers(st, _baseline, now);
      final signature = meshPathSignature(st);
      if (peers.isEmpty && !_lastNonEmpty) {
        // 一直没有活动对端：不发（主控 3 分钟后自己把旧记录标成 stale）
        _signature = signature;
        _baseline = meshTrafficBaseline(st);
        return;
      }
      _lastAttempt = now;
      _signature = signature;
      try {
        await send(id, peers);
        _lastNonEmpty = peers.isNotEmpty;
        _baseline = meshTrafficBaseline(st);
      } on MeshApiException catch (e) {
        if (e.status == 404 && e.code != 'device_not_found') {
          _unsupportedUntil = now.add(unsupportedFor);
          log('喵窝：主控还没有路径上报接口，1 小时后再试');
        } else if (e.status != 429) {
          log('喵窝：路径上报失败 ${e.status} ${e.message}');
        }
      } catch (e) {
        log('喵窝：路径上报失败 $e');
      }
    } finally {
      _reporting = false;
    }
  }

  void stop() {
    _round?.cancel();
    _round = null;
    _sampler?.cancel();
    _sampler = null;
    _pending?.cancel();
    _pending = null;
    _connDebounce?.cancel();
    _connDebounce = null;
    unawaited(_connSub?.cancel());
    _connSub = null;
    _lastConn = null;
    _lastNonEmpty = false;
    _baseline = const {};
    _signature = const {};
  }
}

/// 设备行 / 详情里到这台设备的路径（§2.4）。路径类型以本机内核的实时值为准，中继设备名、中继服务器名从主控的
/// links 补全（本机只知道 `ip:port:vni`）；本机内核里没有这条路（对端闲着、或不在本机的网络映射里）时按主控的 links。
/// 都没有时返回 null（调用方照旧显示「在线 / 空闲」）。[stale] 的灰显、注「x 分钟前」（[at]）。
({String text, bool stale, DateTime? at})? meshPathLabel({
  TsPeer? local,
  MeshPaths? paths,
  required int deviceId,
  String deviceIp = '',
  int? selfId,
  String selfIp = '',
}) {
  final links = paths?.links ?? const <MeshLink>[];
  bool isTarget(MeshLinkEnd? e) => e != null && ((e.isDevice && e.id == deviceId) || (deviceIp.isNotEmpty && e.ip == deviceIp));
  final link = links.firstWhereOrNull((l) => isTarget(l.otherEnd(deviceId: selfId, ip: selfIp)));
  final mine = local == null ? null : meshLocalPath(local);
  if (mine != null) {
    switch (mine.path) {
      case MeshPathKind.direct:
        return (text: '直连', stale: false, at: null);
      case MeshPathKind.peerRelay:
        // 本机认得出的中继设备名优先（主控可能还没认出是哪台），再按中继地址对主控的；都没有不写 IP
        if (local!.peerRelayVia.isNotEmpty) return (text: '经 ${meshShortName(local.peerRelayVia)} 中继', stale: false, at: null);
        final addr = meshRelayAddr(mine.value);
        final named = [?link, ...links]
            .firstWhereOrNull((l) => l.path == MeshPathKind.peerRelay && l.viaAddr == addr && l.viaName.isNotEmpty);
        return (text: named == null ? '经设备中继' : meshLinkText(named), stale: false, at: null);
      default:
        final named = [?link, ...links]
            .firstWhereOrNull((l) => l.path == MeshPathKind.derp && l.derpRegion == mine.value && l.derpName.isNotEmpty);
        return (text: '经中继服务器 ${named?.derpName ?? mine.value}', stale: false, at: null);
    }
  }
  if (link == null) return null;
  return (text: meshLinkText(link), stale: link.stale, at: link.reportedAt);
}

/// 只按主控的一条连接写路径：直连 / 经 X 中继（他人的加「（他人的）」，认不出写「经设备中继」、不写 IP）/ 经中继服务器 Y
String meshLinkText(MeshLink l) => switch (l.path) {
  MeshPathKind.direct => '直连',
  MeshPathKind.peerRelay => l.viaName.isEmpty ? '经设备中继' : '经 ${l.viaName}${l.viaOwner == 'other' ? '（他人的）' : ''} 中继',
  _ => l.derpName.isNotEmpty || l.derpRegion.isNotEmpty ? '经中继服务器 ${l.derpName.isNotEmpty ? l.derpName : l.derpRegion}' : '经中继服务器',
};

enum MeshViaKind { direct, relay, derp, idle, unavailable }

/// 节点上「喵窝」小标点开的气泡内容（与 MeowX 的 MeshViaDetail 同一套）：连到哪台服务器、现在怎么走（大字）、
/// 地址 / 时延（等宽小字）、本机说不清时主控记录的一句。路径以本机内核的实时值为准，名字从主控补全
class MeshViaInfo {
  const MeshViaInfo({required this.target, this.ip, required this.kind, required this.path, this.details = const [], this.panel});

  /// 服务器名（拿不到写地址）
  final String target;

  /// 服务器的喵窝地址
  final String? ip;
  final MeshViaKind kind;

  /// 一句话：「经 qwrt 中继」「直连」「经中继服务器 hkaliyun」…
  final String path;
  final List<String> details;
  final String? panel;
}

MeshViaInfo meshViaInfo({
  String? serverIp,
  required bool meshOn,
  TsStatus? engine,
  MeshPaths? paths,
  List<MeshServer> servers = const [],
  int? selfId,
  String selfIp = '',
  DateTime? now,
}) {
  final ip = serverIp == null || serverIp.isEmpty ? null : serverIp;
  final peer = ip == null ? null : engine?.peerFor(ip: ip);
  final link = ip == null
      ? null
      : paths?.links.firstWhereOrNull((l) => l.otherEnd(deviceId: selfId, ip: selfIp)?.ip == ip);
  // 服务器名：主控 status 的 servers > 主控连接里另一端的名字 > 内核里的主机名
  final linkName = link?.otherEnd(deviceId: selfId, ip: selfIp)?.name ?? '';
  final named = servers.firstWhereOrNull((s) => s.meshIp == ip)?.name ??
      (linkName.isNotEmpty ? linkName : null) ??
      (peer?.name.isNotEmpty == true ? peer!.name : null);
  final target = named ?? ip ?? '?';
  if (!meshOn || engine == null || !engine.running) {
    return MeshViaInfo(target: target, ip: ip, kind: MeshViaKind.unavailable, path: '喵窝没有连着');
  }
  if (peer == null) {
    return MeshViaInfo(target: target, ip: ip, kind: MeshViaKind.unavailable, path: '喵窝设备列表里没有这台服务器');
  }
  final label = meshPathLabel(local: peer, paths: paths, deviceId: -1, deviceIp: ip!, selfId: selfId, selfIp: selfIp);
  final MeshViaKind kind;
  var path = label?.text ?? peer.pathText;
  final details = <String>[];
  if (peer.peerRelay.isNotEmpty) {
    kind = MeshViaKind.relay;
    // 「ip:port:vni:N」只留地址，VNI 对用户没意义
    details.add('中继地址 ${meshRelayAddr(peer.peerRelay)}');
    if (peer.peerRelayLatencyMs case final ms?) details.add('经中继往返 $ms ms');
  } else if (peer.curAddr.isNotEmpty) {
    kind = MeshViaKind.direct;
    details.add('对端地址 ${peer.curAddr}');
  } else if (!peer.active) {
    kind = MeshViaKind.idle;
    path = '空闲：最近没有往它发过包';
    details.add('有流量时先经中继服务器，同时尝试直连或设备中继');
  } else {
    kind = MeshViaKind.derp;
    if (peer.relay.isNotEmpty) details.add('中继服务器区域 ${peer.relay}');
  }
  String? panel;
  if (link != null) {
    if (kind == MeshViaKind.relay && peer.peerRelayVia.isEmpty && link.path == MeshPathKind.peerRelay) {
      // 本机认不出中继设备时，主控那边认出来的补一句
      panel = '主控记录：${meshLinkText(link)}';
    } else if (kind == MeshViaKind.idle || kind == MeshViaKind.derp) {
      panel = '主控记录：${meshLinkText(link)}${link.stale && link.reportedAt != null ? ' · ${_relative(link.reportedAt!, now ?? DateTime.now())}' : ''}';
    }
  }
  return MeshViaInfo(target: target, ip: ip, kind: kind, path: path, details: details, panel: panel);
}

String _relative(DateTime t, DateTime now) {
  final d = now.difference(t);
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1) return '${d.inHours} 小时前';
  return '${d.inDays} 天前';
}

/// 中继设备状态的一行文字（[pendingSince]：保存成开启的时刻，pending 超过 3 分钟提示设备没响应）
String meshRelayStateText(String state, {String message = '', DateTime? pendingSince, DateTime? now}) {
  final base = switch (state) {
    'disabled' => '未开启',
    'pending' => '等待设备响应',
    'active' => '中继中',
    'version_too_old' => 'tailscale 版本太旧',
    'error' => '开启失败',
    'offline' => '设备离线',
    _ => state,
  };
  if (state == 'pending' && pendingSince != null && (now ?? DateTime.now()).difference(pendingSince) > const Duration(minutes: 3)) {
    return '设备未响应，确认已安装新版 MeowX 并在线';
  }
  return message.isEmpty ? base : '$base：$message';
}

/// 中继端口：1024–65535（不接受 0，随机端口没法做端口映射）；空 = 缺省 40000
({int? port, String? error}) parseMeshRelayPort(String text) {
  final t = text.trim();
  if (t.isEmpty) return (port: 40000, error: null);
  final v = int.tryParse(t);
  if (v == null || v < 1024 || v > 65535) return (port: null, error: '端口要在 1024–65535 之间');
  return (port: v, error: null);
}

/// 静态地址：每行（或逗号分隔）一个 `IP:端口`，IPv6 加方括号，最多 4 个；公网检查交给主控
({List<String> endpoints, String? error}) parseMeshStaticEndpoints(String text) {
  final items = text.split(RegExp(r'[\s,，]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (items.length > 4) return (endpoints: const [], error: '静态地址最多 4 个');
  for (final e in items) {
    final m = RegExp(r'^(?:\[([0-9a-fA-F:.]+)\]|(\d{1,3}(?:\.\d{1,3}){3})):(\d{1,5})$').firstMatch(e);
    final port = m == null ? null : int.tryParse(m.group(3)!);
    final ip = m == null ? null : InternetAddressParse.tryParse(m.group(1) ?? m.group(2)!);
    if (m == null || ip == null || port == null || port < 1 || port > 65535) {
      return (endpoints: const [], error: '「$e」不是 IP:端口（IPv6 要加方括号）');
    }
  }
  return (endpoints: items, error: null);
}

/// 不依赖 dart:io 的地址校验（单测与界面共用）
abstract final class InternetAddressParse {
  static Object? tryParse(String s) {
    if (s.contains(':')) {
      try {
        return Uri.parseIPv6Address(s);
      } catch (_) {
        return null;
      }
    }
    try {
      return Uri.parseIPv4Address(s);
    } catch (_) {
      return null;
    }
  }
}
