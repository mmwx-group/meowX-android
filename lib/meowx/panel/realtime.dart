import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';

import '../config/subscription_meta.dart';
import '../state/format.dart';

// 主控实时通道（入口即时切换 + 订阅自动更新，规格 MeowX 仓库 Design/entry-realtime.md）现在在 Go 内核里
// （core/Clash.Meta 的 component/panelrt；桥层 core/meow_realtime.go），这里只是 Dart 一侧的调用与回包解析：
// 以前 Dart 自己连 `/api/secure/ws`，安卓上界面一收通道就断，入口切换也到不了内核；
// 同一主控两条连接（Dart 一条、内核一条）还会多占主控每个用户 16 条的名额，所以 Dart 这条整个去掉了。

/// 核心 `meowRealtime` 动作（参数 → 回包 JSON）。
typedef RealtimeSend = Future<String> Function(Map<String, Object?> params);

/// 内核通道的各个操作。[send] 在 App 里是 `clashCore.clashInterface.invoke(meowRealtime)`，测试里换掉。
class CoreRealtime {
  const CoreRealtime(this.send);

  final RealtimeSend send;

  Future<Map<String, dynamic>> _call(Map<String, Object?> params) async {
    final raw = await send(params);
    if (raw.isEmpty) return const {'error': '核心没有回应'};
    try {
      final v = json.decode(raw);
      return v is Map ? v.cast<String, dynamic>() : const {'error': '回包无法解析'};
    } on FormatException {
      return const {'error': '回包无法解析'};
    }
  }

  /// 要连哪些主控 + 手上各订阅的 rev（桥层落盘，代理运行时才接到内核上）。回错误文字，成功回 null。
  Future<String?> configure(RealtimePlan plan) async {
    final r = await _call({
      'op': 'configure',
      if (plan.activeSource != null) 'activeSource': plan.activeSource,
      'channels': [for (final c in plan.channels) c.toJson()],
      'subs': [for (final s in plan.subs) s.toJson()],
    });
    final e = r['error']?.toString() ?? '';
    return e.isEmpty ? null : e;
  }

  /// 待更新队列（内核通知过、Dart 还没处理完的订阅变更）。
  Future<List<SubChange>> pending() async {
    final items = (await _call({'op': 'pending'}))['items'];
    if (items is! List) return const [];
    return [
      for (final it in items)
        if (it is Map) SubChange.fromJson(it.cast<String, dynamic>()),
    ];
  }

  Future<void> ack(List<SubChange> items) async {
    if (items.isEmpty) return;
    await _call({
      'op': 'ack',
      'items': [for (final it in items) it.toJson()],
    });
  }

  /// 清掉来自这个主控的入口覆盖（退出登录、这个主控的订阅都删了）。回清掉的条数。
  Future<int> clear(String base) async {
    if (base.isEmpty) return 0;
    final n = (await _call({'op': 'clear', 'source': base}))['cleared'];
    return n is num ? n.toInt() : 0;
  }

  /// 换网：退避中的通道提前重连。
  Future<void> kick() => _call({'op': 'kick'});

  Future<List<EntryOverride>> entries() async => parseEntryOverrides((await _call({'op': 'entries'}))['entries']);

  /// 管理员自选入口（规格 MeowX 仓库 Design/entry-pick.md §2）：把这台设备在链 [chainId] 上固定到入口 [ip]。
  /// 内核只收这条链健康的候选（IPv4 / IPv6 都可以；配置里 IPv6 关着时不收 IPv6）。回错误文字，成功回 null。
  Future<String?> pin(int chainId, String ip) async {
    final e = (await _call({'op': 'pin', 'chainId': chainId, 'ip': ip}))['error']?.toString() ?? '';
    return e.isEmpty ? null : e;
  }

  /// 恢复跟随主控（删掉这条链的固定）。回错误文字，成功回 null。
  Future<String?> unpin(int chainId) async {
    final e = (await _call({'op': 'unpin', 'chainId': chainId}))['error']?.toString() ?? '';
    return e.isEmpty ? null : e;
  }

  /// 本机到这条链各健康候选入口的 TCP 建连耗时（内核直连、绑物理网卡、2 秒超时、并发）：IP → 毫秒，null = 超时 / 连不上。
  /// 内核报错（没有这条链、不知道端口）时抛 [EntryProbeException]。
  Future<Map<String, int?>> probe(int chainId) async {
    final r = await _call({'op': 'probe', 'chainId': chainId});
    final err = r['error']?.toString() ?? '';
    if (err.isNotEmpty) throw EntryProbeException(err);
    return parseEntryProbes(r['results']);
  }
}

class EntryProbeException implements Exception {
  const EntryProbeException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 内核 `probe` 的结果：`[{ip, ms?}]` → IP → 毫秒（缺 = 超时）
Map<String, int?> parseEntryProbes(Object? list) {
  if (list is! List) return const {};
  return {
    for (final it in list)
      if (it is Map && (it['ip']?.toString() ?? '').isNotEmpty) it['ip'].toString(): it['ms'] is num ? (it['ms'] as num).toInt() : null,
  };
}

/// 转发链入口组的一个成员（规格 entry-pick §1 `candidates`，只有管理员的连接才有）
class EntryCandidate {
  const EntryCandidate({required this.ip, this.name, this.healthy = false, this.exitMs});

  final String ip;

  /// 入口服务器名称；没有为 null
  final String? name;

  /// 主控判定这台入口能用
  final bool healthy;

  /// 主控测的这台入口到出口的总延迟（毫秒）；不知道为 null
  final int? exitMs;

  /// 界面上的名字：没名字用 IP
  String get label => name ?? ip;

  EntryCandidate withExitMs(int? ms) => EntryCandidate(ip: ip, name: name, healthy: healthy, exitMs: ms);

  static EntryCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ip = raw['ip']?.toString().trim() ?? '';
    if (ip.isEmpty) return null;
    final name = raw['name'] is String ? (raw['name'] as String).trim() : '';
    return EntryCandidate(
      ip: ip,
      name: name.isEmpty ? null : name,
      healthy: raw['healthy'] == true,
      exitMs: raw['exitMs'] is num ? (raw['exitMs'] as num).toInt() : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is EntryCandidate && other.ip == ip && other.name == name && other.healthy == healthy && other.exitMs == exitMs;

  @override
  int get hashCode => Object.hash(ip, name, healthy, exitMs);
}

/// 入口组策略的中文（规格 entry-pick §3）；不认识的原样
String entryStrategyLabel(String strategy) => switch (strategy) {
  'round_robin' => '轮询',
  'lowest_latency' => '最低延迟优先',
  'priority' => '主备',
  'least_conn' => '最少连接',
  'weighted' => '加权',
  'percentage' => '按剩余流量',
  'cycle' => '按周期',
  _ => strategy,
};

/// 入口覆盖表的一条（内核 entryoverride.View）：主控把节点 [server] 指定成这几个入口 IP。
class EntryOverride {
  const EntryOverride({
    required this.server,
    required this.ips,
    this.rev = 0,
    this.chainId = 0,
    this.source = '',
    this.updatedAt = 0,
    this.active = false,
    this.ports,
    this.names,
    this.candidates,
    this.group,
    this.strategy,
    this.pinned,
  });

  final String server;
  final List<String> ips;
  final int rev;
  final int chainId;

  /// 来自哪个主控（规范化的 base）
  final String source;

  /// 本机换上这份入口的时间（毫秒）
  final int updatedAt;

  /// 当前配置里有节点的 server 等于这个键（只有这时内核才会用它）
  final bool active;

  /// 这个入口的端口（规格 §1「入口端口」，2026-11-17 加）：节点端口在里面才算转发节点。
  /// null = 老主控没给，照旧只比 server；空 = 链上还没有节点，不匹配任何节点。
  /// 为什么要它：转发链入口所在的机器上另开的直连节点 server 和入口键一样，只比 server 会被当成转发节点。
  final List<int>? ports;

  /// 入口服务器名称（规格 §2.2，2026-11-19 加）：入口 IP → 主控里那台入口服务器的名字，只给界面显示。
  /// 只有管理员账号的连接才有；没有名字的 IP 不在表里，一个都没有时为 null（照旧只显示 IP）。
  final Map<String, String>? names;

  /// 这条链入口组的全部成员（规格 entry-pick §1，2026-12-04 加）：只有管理员的连接才有；null = 没得选（普通用户、单台入口组、老主控）
  final List<EntryCandidate>? candidates;

  /// 入口组名称 / 策略原文（只显示）
  final String? group;
  final String? strategy;

  /// 这台设备在这条链上固定的入口 IP（规格 entry-pick §2）；没固定为 null
  final String? pinned;

  /// 管理员能在气泡里选入口
  bool get canPick => candidates?.isNotEmpty == true;

  /// 固定的那个入口（在候选里找）；没固定为 null
  EntryCandidate? get pinnedCandidate {
    final ip = pinned;
    if (ip == null) return null;
    return candidates?.firstWhereOrNull((c) => c.ip == ip) ?? EntryCandidate(ip: ip, healthy: true);
  }

  /// 「主控现在用」：发布集合里的入口，有名字写名字（候选里的名字优先，其次 names），没有写 IP
  List<String> get followingLabels => [for (final ip in ips) candidates?.firstWhereOrNull((c) => c.ip == ip)?.name ?? names?[ip] ?? ip];

  /// 候选入口在界面上的写法：有名称「名称（IP）」，没有就是 IP
  String ipLabelOf(EntryCandidate c) => c.name == null ? c.ip : '${c.name}（${c.ip}）';

  /// 这个 IP 在界面上的写法：有名称「香港入口 A（203.0.113.11）」，没有就是 IP
  String ipLabel(String ip) {
    final name = names?[ip];
    return name == null ? ip : '$name（$ip）';
  }

  factory EntryOverride.fromJson(Map<String, dynamic> j) => EntryOverride(
    server: j['server']?.toString() ?? '',
    ips: [
      for (final ip in (j['ips'] is List ? j['ips'] as List : const []))
        if (ip.toString().isNotEmpty) ip.toString(),
    ],
    rev: (j['rev'] as num?)?.toInt() ?? 0,
    chainId: (j['chainId'] as num?)?.toInt() ?? 0,
    source: j['source']?.toString() ?? '',
    updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
    active: j['active'] == true,
    ports: j['ports'] is List ? [for (final p in j['ports'] as List) if (p is num) p.toInt()] : null,
    names: _parseNames(j['names']),
    candidates: j['candidates'] is List ? [for (final c in j['candidates'] as List) ?EntryCandidate.fromJson(c)] : null,
    group: _text(j['group']),
    strategy: _text(j['strategy']),
    pinned: _text(j['pinned']),
  );

  static String? _text(Object? v) {
    final s = v is String ? v.trim() : '';
    return s.isEmpty ? null : s;
  }

  /// 名称表：不是对象 = 没有；值不是字符串 / 空白的那一项跳过（内核已经按集合筛过、截过长度）
  static Map<String, String>? _parseNames(Object? raw) {
    if (raw is! Map) return null;
    final out = <String, String>{
      for (final MapEntry(:key, :value) in raw.entries)
        if (value is String && value.trim().isNotEmpty) key.toString(): value.trim(),
    };
    return out.isEmpty ? null : out;
  }

  /// 端口 [port] 的节点用不用这条覆盖：没给端口集合（老主控）时都用。
  bool matchesPort(int? port) => ports == null || (port != null && ports!.contains(port));

  @override
  bool operator ==(Object other) =>
      other is EntryOverride &&
      other.server == server &&
      other.rev == rev &&
      other.active == active &&
      other.updatedAt == updatedAt &&
      other.ips.join(',') == ips.join(',') &&
      other.ports?.join(',') == ports?.join(',') &&
      // 同一个 rev 也可能补上名称（主控升级后的快照），名称要算进来，界面才会跟着换
      _namesKey(other.names) == _namesKey(names) &&
      // 候选的健康 / 本机固定同 rev 也会变（主控 reason:"probe" 的补字段）
      const ListEquality<EntryCandidate>().equals(other.candidates, candidates) &&
      other.chainId == chainId &&
      other.group == group &&
      other.strategy == strategy &&
      other.pinned == pinned;

  @override
  int get hashCode => Object.hash(
    server,
    rev,
    active,
    updatedAt,
    ips.join(','),
    ports?.join(','),
    _namesKey(names),
    candidates == null ? null : Object.hashAll(candidates!),
    pinned,
  );

  static String? _namesKey(Map<String, String>? m) =>
      m == null ? null : (m.entries.map((e) => '${e.key}=${e.value}').toList()..sort()).join('\n');
}

/// 解析核心 `entries` 的列表；只留有 IP 的。
List<EntryOverride> parseEntryOverrides(Object? list) {
  if (list is! List) return const [];
  return [
    for (final it in list)
      if (it is Map) EntryOverride.fromJson(it.cast<String, dynamic>()),
  ].where((e) => e.server.isNotEmpty && e.ips.isNotEmpty).toList();
}

/// 节点 server 的规范写法（同内核 entryoverride.NormalizeKey）：IPv6 去方括号与 zone、IPv4-mapped 还原成 IPv4，
/// 按地址字节比；域名小写、去掉结尾的点。
String entryKeyOf(String server) {
  var s = server.trim();
  if (s.startsWith('[') && s.endsWith(']')) s = s.substring(1, s.length - 1);
  final zone = s.indexOf('%');
  final bare = zone > 0 ? s.substring(0, zone) : s;
  final ip = InternetAddress.tryParse(bare);
  if (ip != null) {
    final raw = ip.rawAddress;
    // ::ffff:a.b.c.d → a.b.c.d
    if (raw.length == 16 && raw.sublist(0, 10).every((b) => b == 0) && raw[10] == 0xff && raw[11] == 0xff) {
      return raw.sublist(12).join('.');
    }
    return raw.length == 4 ? raw.join('.') : raw.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
  var host = s.toLowerCase();
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  return host;
}

/// 节点（[server] + [port]）现在生效的主控指定入口；没有为 null。主控给了端口集合时节点端口要在里面（规格 §6）。
EntryOverride? entryOverrideFor(String server, List<EntryOverride> entries, {int? port}) {
  if (server.trim().isEmpty) return null;
  final key = entryKeyOf(server);
  for (final e in entries) {
    if (e.active && e.ips.isNotEmpty && entryKeyOf(e.server) == key && e.matchesPort(port)) return e;
  }
  return null;
}

/// 节点详情里的一行：「主控指定入口 203.0.113.11, 203.0.113.12 · 3 分钟前」（时间是本机换上这份入口的时间）。
/// 主控给了入口服务器名称时写成「主控指定入口 香港入口 A（203.0.113.11）, 203.0.113.12 · 3 分钟前」，没名称的 IP 只写 IP。
String entryOverrideLabel(EntryOverride e, {DateTime? now}) {
  final ips = e.ips.map(e.ipLabel).join(', ');
  if (e.updatedAt <= 0) return '主控指定入口 $ips';
  return '主控指定入口 $ips · ${fmtRelative(DateTime.fromMillisecondsSinceEpoch(e.updatedAt), now)}';
}

/// 主控拉取接口 `GET /user/forward/entry-state` 的应答里链 [chainId] 各候选的「到出口」延迟：IP → 毫秒（不知道的不在表里）。
/// 只有管理员的应答带候选；同一条链有几个键（IPv4 / IPv6 域名）时合在一起。
Map<String, int> parseEntryStateExitMs(Object? body, int chainId) {
  final entries = body is Map ? body['entries'] : null;
  if (entries is! List) return const {};
  final out = <String, int>{};
  for (final e in entries) {
    if (e is! Map || (e['chainId'] as num?)?.toInt() != chainId || e['candidates'] is! List) continue;
    for (final c in e['candidates'] as List) {
      final cand = EntryCandidate.fromJson(c);
      if (cand?.exitMs != null) out[cand!.ip] = cand.exitMs!;
    }
  }
  return out;
}

/// 总延迟的颜色档（规格 entry-pick §2）：< 80 ms 绿、80–200 橙、超过 200 / 超时红
enum EntryLatencyTone { good, fair, bad }

/// 一个候选入口在气泡里右边那两行：[total] 粗体总数、[detail] 第二行两段；[tone] 为 null = 还在测（不上色）
class EntryLatencyText {
  const EntryLatencyText(this.total, this.detail, this.tone);
  final String total;
  final String detail;
  final EntryLatencyTone? tone;

  /// [local]：本机到入口（已测完时 null = 超时）；[measured] = 本机测完了没；[exitMs]：主控测的到出口
  factory EntryLatencyText.of({required EntryCandidate c, required bool measured, int? local}) {
    if (!c.healthy) return const EntryLatencyText('异常', '主控判定不可用', EntryLatencyTone.bad);
    final exit = c.exitMs;
    if (!measured) return EntryLatencyText('…', exit == null ? '测量中 · 到出口未知' : '测量中 · 到出口 $exit', null);
    if (local == null) return EntryLatencyText('超时', exit == null ? '本机 超时 · 到出口未知' : '本机 超时 + 到出口 $exit', EntryLatencyTone.bad);
    final total = local + (exit ?? 0);
    final tone = total < 80
        ? EntryLatencyTone.good
        : total <= 200
        ? EntryLatencyTone.fair
        : EntryLatencyTone.bad;
    return EntryLatencyText('$total ms', exit == null ? '本机 $local · 到出口未知' : '本机 $local + 到出口 $exit', tone);
  }
}

/// 内核推来的「入口固定已解除」（`meowEntryPinReleased`，规格 entry-pick §2 自动回退）
class EntryPinRelease {
  const EntryPinRelease({required this.chainId, required this.ip, this.name, this.reason = '', this.following = const [], this.at});

  final int chainId;
  final String ip;
  final String? name;

  /// unhealthy（主控判定异常）/ removed（已移出入口组）/ deleted（链已删除）
  final String reason;

  /// 现在跟着的入口（内核给的「名称（IP）」写法）
  final List<String> following;

  /// 内核做出回退的时间
  final DateTime? at;

  String get label => name ?? ip;

  static EntryPinRelease? fromCoreEvent(Object? raw) {
    if (raw is! Map) return null;
    final chain = (raw['chainId'] as num?)?.toInt() ?? 0;
    final ip = raw['ip']?.toString() ?? '';
    if (chain <= 0 || ip.isEmpty) return null;
    final name = raw['name'] is String ? (raw['name'] as String).trim() : '';
    final at = (raw['at'] as num?)?.toInt();
    return EntryPinRelease(
      chainId: chain,
      ip: ip,
      name: name.isEmpty ? null : name,
      reason: raw['reason']?.toString() ?? '',
      following: [
        for (final f in (raw['follow'] is List ? raw['follow'] as List : const []))
          if (f.toString().isNotEmpty) f.toString(),
      ],
      at: at == null || at <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(at),
    );
  }

  String get reasonText => switch (reason) {
    'unhealthy' => '主控判定异常',
    'removed' => '已移出入口组',
    _ => '链已删除',
  };

  /// 提醒的标题与正文（规格 entry-pick §3）
  String get title => '$label 不可用';

  String body({DateTime? now}) {
    final t = at ?? now ?? DateTime.now();
    final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final follow = following.isEmpty ? '主控指定的入口' : following.map(_bareName).join('、');
    return '主控 $hm 判定它不通。这台设备已回到跟随主控，现在走$follow。它恢复后不会自动再固定回去。';
  }

  /// 「香港入口 A（203.0.113.11）」→「香港入口 A」：提醒里只写名字，没名字时就是 IP
  static String _bareName(String label) {
    final i = label.indexOf('（');
    return i > 0 && label.endsWith('）') ? label.substring(0, i) : label;
  }

  /// 日志一行（App 这一侧，内核那边也记了一行）
  String get logLine =>
      '[Entry] chain $chainId：固定的入口 ${name == null ? ip : '$name（$ip）'} 不可用（$reasonText），回到跟随主控'
      '${following.isEmpty ? '' : '（${following.join('、')}）'}';
}
