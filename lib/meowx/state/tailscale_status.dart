import 'dart:convert';

import 'package:meowx/clash/clash.dart';
import 'package:meowx/enum/enum.dart';
import 'package:flutter/foundation.dart';

/// 内核里 tailscale 出站（喵窝 / 订阅里的组网节点）的状态（核心 meowTailscaleStatus，见 core/meow_tailscale.go
/// 与 core/Clash.Meta/adapter/outbound/tailscale_status.go）。
class TsStatus {
  const TsStatus({required this.state, this.authUrl = '', this.self, this.peers = const [], this.health = const []});

  /// NotStarted / NoState / NeedsLogin / NeedsMachineAuth / Stopped / Starting / Running
  final String state;
  final String authUrl;

  /// 本机（登记过才有）
  final TsPeer? self;
  final List<TsPeer> peers;
  final List<String> health;

  bool get running => state == 'Running';
  bool get needsLogin => state == 'NeedsLogin';

  static TsStatus? parse(Object? o) {
    if (o is! Map) return null;
    return TsStatus(
      state: o['state']?.toString() ?? '',
      authUrl: o['authURL']?.toString() ?? '',
      self: TsPeer.parse(o['self']),
      peers: [for (final p in (o['peers'] is List ? o['peers'] as List : const [])) ?TsPeer.parse(p)],
      health: [for (final h in (o['health'] is List ? o['health'] as List : const [])) h.toString()],
    );
  }

  /// 对端里找主控设备列表的那一台：先按编号（Headscale 的 StableID 就是数字编号），再按地址
  TsPeer? peerFor({int? id, String ip = ''}) {
    for (final p in peers) {
      if (id != null && p.id == id) return p;
    }
    if (ip.isEmpty) return null;
    for (final p in peers) {
      if (p.addresses.contains(ip)) return p;
    }
    return null;
  }

  /// 一行状态（「组网」页 Tailscale 那一项）
  String get stateText => switch (state) {
    'Running' => '已连接',
    'NeedsLogin' => '需要登录',
    'NeedsMachineAuth' => '等待管理员批准这台设备',
    'Stopped' => '已停止',
    'NotStarted' => '还没启动',
    _ => '连接中…',
  };
}

class TsPeer {
  const TsPeer({
    this.id,
    required this.name,
    this.dnsName = '',
    this.addresses = const [],
    this.online = false,
    this.active = false,
    this.curAddr = '',
    this.relay = '',
    this.peerRelay = '',
    this.peerRelayVia = '',
    this.peerRelayLatencyMs,
    this.rxBytes,
    this.txBytes,
    this.lastHandshake,
    this.lastSeen,
  });

  final int? id;
  final String name;
  final String dnsName;
  final List<String> addresses;
  final bool online;
  final bool active;

  /// 直连用的地址（空 = 没打通直连，走中继）
  final String curAddr;

  /// 经中继服务器时的 DERP 区域代码（meowx-7 / meowx-7-alt；旧内核是区域编号）
  final String relay;

  /// 经设备中继时的中继地址与 VNI（同官方 tailscaled：`ip:port:vni:N`）；不经设备中继为空
  final String peerRelay;

  /// 内核认出来的中继设备名（MagicDNS 短名）；认不出为空
  final String peerRelayVia;

  /// 最近一次经中继 ping 对端的往返毫秒数
  final int? peerRelayLatencyMs;

  /// 这个对端的 WireGuard 会话累计收发字节、最近一次握手（旧内核没有）
  final int? rxBytes;
  final int? txBytes;
  final DateTime? lastHandshake;
  final DateTime? lastSeen;

  bool get direct => curAddr.isNotEmpty;

  /// 「经 X 中继」/「直连」/「经中继服务器 区域」/「空闲」（与 MeowX 同一写法；中继设备只写名字、不写 IP，认不出写「经设备中继」）。
  /// 设备之间按需打通：最近没流量、也没有直连地址的还没真正连过（relay 只是对方的家中继），写「空闲」
  String get pathText {
    if (peerRelay.isNotEmpty) return peerRelayVia.isEmpty ? '经设备中继' : '经 ${meshShortName(peerRelayVia)} 中继';
    if (direct) return '直连';
    if (!active) return '空闲';
    return relay.isEmpty ? '经中继服务器' : '经中继服务器 $relay';
  }

  static TsPeer? parse(Object? o) {
    if (o is! Map) return null;
    return TsPeer(
      id: int.tryParse(o['id']?.toString() ?? ''),
      name: o['name']?.toString() ?? '',
      dnsName: o['dnsName']?.toString() ?? '',
      addresses: [for (final a in (o['addresses'] is List ? o['addresses'] as List : const [])) a.toString()],
      online: o['online'] == true,
      active: o['active'] == true,
      curAddr: o['curAddr']?.toString() ?? '',
      relay: o['relay']?.toString() ?? '',
      peerRelay: o['peerRelay']?.toString() ?? '',
      peerRelayVia: o['peerRelayVia']?.toString() ?? '',
      peerRelayLatencyMs: _int(o['peerRelayLatencyMs']),
      rxBytes: _int(o['rxBytes']),
      txBytes: _int(o['txBytes']),
      lastHandshake: DateTime.tryParse(o['lastHandshake']?.toString() ?? ''),
      lastSeen: DateTime.tryParse(o['lastSeen']?.toString() ?? ''),
    );
  }
}

/// 设备名的短名：MagicDNS 名去掉后缀（`qwrt.mesh.example.com.` → `qwrt`）
String meshShortName(String name) {
  final i = name.indexOf('.');
  return i <= 0 ? name : name.substring(0, i);
}

int? _int(Object? v) => switch (v) {
  int i => i,
  num n => n.toInt(),
  _ => null,
};

/// 核心的回包：{status: …|null, error?}。没有这个出站 → (null, null)；旧核心不认这个动作 → 抛出 / 回 null，按拿不到处理。
({TsStatus? status, String? error}) parseTsStatusResponse(String? raw) {
  if (raw == null || raw.isEmpty) return (status: null, error: null);
  try {
    final o = json.decode(raw);
    if (o is! Map) return (status: null, error: null);
    final err = o['error']?.toString();
    return (status: TsStatus.parse(o['status']), error: (err == null || err.isEmpty) ? null : err);
  } catch (_) {
    return (status: null, error: null);
  }
}

/// 单测换掉问核心的那一步（不碰核心）。
@visibleForTesting
Future<({TsStatus? status, String? error})> Function(String name)? debugFetchTailscaleStatus;

/// 问核心名字是 [name] 的 tailscale 出站的状态（没启动的会先启动）。
Future<({TsStatus? status, String? error})> fetchTailscaleStatus(String name, {Duration timeout = const Duration(seconds: 5)}) async {
  final debug = debugFetchTailscaleStatus;
  if (debug != null) return debug(name);
  try {
    final raw = await clashCore.clashInterface.invoke<String?>(
      method: ActionMethod.meowTailscaleStatus,
      data: json.encode({'name': name, 'timeout': timeout.inMilliseconds}),
      timeout: timeout + const Duration(seconds: 3),
    );
    return parseTsStatusResponse(raw);
  } catch (e) {
    return (status: null, error: null);
  }
}
