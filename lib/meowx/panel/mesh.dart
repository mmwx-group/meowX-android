import 'client.dart';

/// 主控 `GET /api/user/mesh/status` 的应答：喵窝能不能用（只认启用中的管理员）。
class MeshPanelStatus {
  const MeshPanelStatus({
    required this.available,
    this.reason = '',
    this.message = '',
    this.controlUrl = '',
    this.magicDns = '',
    this.joinedAdmin = '',
    this.accessScope = '',
    this.deviceLimit,
    this.servers = const [],
    this.deviceRelay,
  });

  final bool available;

  /// not_admin / disabled / starting（可用时为空）
  final String reason;
  final String message;

  /// 控制地址：主控套了 CDN 时是不经 CDN 的独立控制入口 / 中继地址（不要用主控网址）
  final String controlUrl;
  final String magicDns;

  /// 加入了哪位管理员的喵窝（用户名）：与他、以及加入他的其它账号在同一网络，设备与站点双向互通。
  /// 空 = 独立喵窝（老主控不发这个字段）
  final String joinedAdmin;

  /// 访问范围：servers（仅服务器）/ sites（服务器 + 管理员站点）/ full（完全互通）；旧主控没有这个字段 = 空（不显示）
  final String accessScope;

  /// 设备上限：0 = 不限；旧主控没有这个字段 = null（不显示）
  final int? deviceLimit;

  /// （预留）可经喵窝连接的服务器：主控将来在 status 里多给的 `servers`；没有 = 空（不显示）
  final List<MeshServer> servers;

  /// 设备中继的开关（接口稿 MEOWX_MESH_PEER_RELAY_API）；旧主控没有这个字段 = null：不支持，隐藏全部中继界面、不上报路径
  final MeshDeviceRelayFlag? deviceRelay;

  static MeshPanelStatus parse(Map<String, dynamic> r) {
    final err = r['error']?.toString() ?? '';
    if (err.isNotEmpty && r['available'] == null) throw PanelException(err);
    final available = r['available'] == true;
    return MeshPanelStatus(
      available: available,
      reason: available ? '' : (r['reason']?.toString() ?? 'disabled'),
      message: r['message']?.toString() ?? '',
      controlUrl: r['control_url']?.toString() ?? '',
      magicDns: r['magic_dns']?.toString() ?? '',
      joinedAdmin: (r['joined_admin']?.toString() ?? '').trim(),
      accessScope: (r['access_scope']?.toString() ?? '').trim().toLowerCase(),
      deviceLimit: _int(r['device_limit']),
      servers: [for (final s in (r['servers'] is List ? r['servers'] as List : const [])) ?MeshServer.parse(s)],
      deviceRelay: available ? MeshDeviceRelayFlag.parse(r['device_relay']) : null,
    );
  }
}

/// status 的 `device_relay`：管理员开没开放设备中继、中继设备要求的 tailscaled 最低版本、本账号能不能设全员共享。
class MeshDeviceRelayFlag {
  const MeshDeviceRelayFlag({required this.enabled, this.minVersion = '', this.canShare = false});

  final bool enabled;
  final String minVersion;
  final bool canShare;

  static MeshDeviceRelayFlag? parse(Object? o) {
    if (o is! Map) return null;
    return MeshDeviceRelayFlag(
      enabled: o['enabled'] == true,
      minVersion: o['min_version']?.toString() ?? '',
      canShare: o['can_share'] == true,
    );
  }
}

/// 路径的三种取值（上报与主控汇总共用）
abstract final class MeshPathKind {
  static const direct = 'direct';
  static const peerRelay = 'peer_relay';
  static const derp = 'derp';
}

/// `GET /user/mesh/paths` 里一条连接的一端。`type`：device / server / other（其他账号的设备，没有名字）
class MeshLinkEnd {
  const MeshLinkEnd({required this.type, this.id, this.name = '', this.ip = ''});

  final String type;
  final int? id;
  final String name;
  final String ip;

  bool get isDevice => type == 'device';

  static MeshLinkEnd parse(Object? o) {
    if (o is! Map) return const MeshLinkEnd(type: 'other');
    return MeshLinkEnd(
      type: o['type']?.toString() ?? 'other',
      id: _int(o['id']),
      name: o['name']?.toString() ?? '',
      ip: o['ip']?.toString() ?? '',
    );
  }
}

/// 两端之间的一条连接（主控按两端的上报汇总）。
class MeshLink {
  const MeshLink({
    required this.a,
    required this.b,
    required this.path,
    this.viaDeviceId,
    this.viaName = '',
    this.viaOwner = '',
    this.viaAddr = '',
    this.derpRegion = '',
    this.derpName = '',
    this.reportedBy = '',
    this.reportedAt,
    this.stale = false,
  });

  final MeshLinkEnd a;
  final MeshLinkEnd b;

  /// [MeshPathKind] 之一；认不出的连接丢掉
  final String path;

  /// 经哪台设备中继（只有 peer_relay；主控对不上是哪台时没有，只有 [viaAddr]）
  final int? viaDeviceId;
  final String viaName;

  /// self / other（中继设备属于其他账号）
  final String viaOwner;

  /// 中继的 `ip:port`
  final String viaAddr;

  /// 经哪台中继服务器（只有 derp）：区域代码与运行它的服务器名
  final String derpRegion;
  final String derpName;

  /// a / b / both
  final String reportedBy;
  final DateTime? reportedAt;

  /// 最近一次上报超过 3 分钟：灰显并注「x 分钟前」
  final bool stale;

  /// 另一端（[ip] 是本机这端的喵窝地址；带 [deviceId] 时按编号对）
  MeshLinkEnd? otherEnd({int? deviceId, String ip = ''}) {
    bool mine(MeshLinkEnd e) => (deviceId != null && e.isDevice && e.id == deviceId) || (ip.isNotEmpty && e.ip == ip);
    if (mine(a)) return b;
    if (mine(b)) return a;
    return null;
  }

  static MeshLink? parse(Object? o) {
    if (o is! Map) return null;
    final path = o['path']?.toString() ?? '';
    if (path != MeshPathKind.direct && path != MeshPathKind.peerRelay && path != MeshPathKind.derp) return null;
    final via = o['via'], derp = o['derp'];
    return MeshLink(
      a: MeshLinkEnd.parse(o['a']),
      b: MeshLinkEnd.parse(o['b']),
      path: path,
      viaDeviceId: via is Map ? _int(via['device_id']) : null,
      viaName: via is Map ? via['name']?.toString() ?? '' : '',
      viaOwner: via is Map ? via['owner']?.toString() ?? '' : '',
      viaAddr: o['via_addr']?.toString() ?? '',
      derpRegion: derp is Map ? derp['region_code']?.toString() ?? '' : '',
      derpName: derp is Map ? derp['name']?.toString() ?? '' : '',
      reportedBy: o['reported_by']?.toString() ?? '',
      reportedAt: DateTime.tryParse(o['reported_at']?.toString() ?? ''),
      stale: o['stale'] == true,
    );
  }
}

/// 经一台中继设备的一个会话：两端（他人的设备是 `other`，没有名字）与流量。
class MeshRelaySession {
  const MeshRelaySession({required this.vni, required this.a, required this.b, this.bytes = 0, this.since});

  final int vni;
  final MeshLinkEnd a;
  final MeshLinkEnd b;
  final int bytes;
  final DateTime? since;

  static MeshRelaySession? parse(Object? o) {
    if (o is! Map) return null;
    return MeshRelaySession(
      vni: _int(o['vni']) ?? 0,
      a: MeshLinkEnd.parse(o['a']),
      b: MeshLinkEnd.parse(o['b']),
      bytes: _int(o['bytes']) ?? 0,
      since: DateTime.tryParse(o['since']?.toString() ?? ''),
    );
  }
}

/// 本账号可见的一台中继设备（paths 的 `relays[]`）。他人共享的只有编号、名字、主人与状态，没有会话。
class MeshRelayDevice {
  const MeshRelayDevice({
    required this.deviceId,
    this.name = '',
    this.owner = '',
    this.share = '',
    this.state = '',
    this.port,
    this.sessions = const [],
    this.unmatchedSessions = 0,
  });

  final int deviceId;
  final String name;

  /// self / other
  final String owner;
  final String share;
  final String state;
  final int? port;
  final List<MeshRelaySession> sessions;

  /// 只有中继设备上报、两端都没对上的会话数（「另有 n 个未识别的连接」）
  final int unmatchedSessions;

  bool get mine => owner == 'self';

  static MeshRelayDevice? parse(Object? o) {
    if (o is! Map) return null;
    final id = _int(o['device_id']);
    if (id == null) return null;
    return MeshRelayDevice(
      deviceId: id,
      name: o['name']?.toString() ?? '',
      owner: o['owner']?.toString() ?? '',
      share: o['share']?.toString() ?? '',
      state: o['state']?.toString() ?? '',
      port: _int(o['port']),
      sessions: [for (final x in (o['sessions'] is List ? o['sessions'] as List : const [])) ?MeshRelaySession.parse(x)],
      unmatchedSessions: _int(o['unmatched_sessions']) ?? 0,
    );
  }
}

/// `GET /user/mesh/paths` 的应答。
class MeshPaths {
  const MeshPaths({this.updatedAt, this.links = const [], this.relays = const []});

  final DateTime? updatedAt;
  final List<MeshLink> links;
  final List<MeshRelayDevice> relays;

  static MeshPaths parse(Map<String, dynamic> r) => MeshPaths(
    updatedAt: DateTime.tryParse(r['updated_at']?.toString() ?? ''),
    links: [for (final x in (r['links'] is List ? r['links'] as List : const [])) ?MeshLink.parse(x)],
    relays: [for (final x in (r['relays'] is List ? r['relays'] as List : const [])) ?MeshRelayDevice.parse(x)],
  );
}

/// 一台设备的中继配置与状态（`GET /user/mesh/relay` 的一项，也是 PUT 的应答）。
class MeshRelayConfig {
  const MeshRelayConfig({
    required this.deviceId,
    this.enabled = false,
    this.port = 40000,
    this.staticEndpoints = const [],
    this.ddnsHost = '',
    this.share = 'self',
    this.state = 'disabled',
    this.message = '',
    this.capable = false,
    this.tailscaleVersion = '',
    this.reportedAt,
  });

  final int deviceId;
  final bool enabled;
  final int port;
  final List<String> staticEndpoints;
  final String ddnsHost;

  /// self / all
  final String share;

  /// disabled / pending / active / version_too_old / error / offline
  final String state;
  final String message;

  /// 这台设备上报过（装的是支持设备中继的 MeowX 版本）：只对它显示开关
  final bool capable;
  final String tailscaleVersion;
  final DateTime? reportedAt;

  static MeshRelayConfig? parse(Object? o) {
    if (o is! Map) return null;
    final id = _int(o['device_id']);
    if (id == null) return null;
    return MeshRelayConfig(
      deviceId: id,
      enabled: o['enabled'] == true,
      port: _int(o['port']) ?? 40000,
      staticEndpoints: _strings(o['static_endpoints']),
      ddnsHost: o['ddns_host']?.toString() ?? '',
      share: o['share']?.toString() == 'all' ? 'all' : 'self',
      state: o['state']?.toString() ?? 'disabled',
      message: o['message']?.toString() ?? '',
      capable: o['capable'] == true,
      tailscaleVersion: o['tailscale_version']?.toString() ?? '',
      reportedAt: DateTime.tryParse(o['reported_at']?.toString() ?? ''),
    );
  }
}

/// 访问范围的一行文字（喵窝页状态行下）；认不出 / 没有时 null（不显示）。
String? meshAccessScopeText(String scope) => switch (scope) {
  'servers' => '访问范围：仅服务器',
  'sites' => '访问范围：服务器 + 管理员站点',
  'full' => '访问范围：完全互通',
  _ => null,
};

/// 设备上限的显示：0 = 不限。
String meshDeviceLimitText(int limit) => limit <= 0 ? '不限' : '$limit 台';

/// （预留）可经喵窝连接的一台服务器（status 的 `servers[]`）。宽松解析：没有名称或喵窝地址的条目丢掉。
class MeshServer {
  const MeshServer({required this.name, required this.meshIp, this.serverId});

  final String name;

  /// 服务器在喵窝里的地址（100.64.x.y）
  final String meshIp;
  final int? serverId;

  static MeshServer? parse(Object? o) {
    if (o is! Map) return null;
    final name = (o['name']?.toString() ?? '').trim();
    final ip = (o['mesh_ip']?.toString() ?? '').trim();
    if (name.isEmpty || ip.isEmpty) return null;
    return MeshServer(name: name, meshIp: ip, serverId: _int(o['server_id']));
  }
}

/// 主控里的一台设备（`mesh/devices` 的 devices[]，以及同网络里别人的设备 shared_devices[]）。
class MeshDevice {
  const MeshDevice({
    required this.id,
    required this.name,
    this.ipv4 = '',
    this.online = false,
    this.lastSeen,
    this.routes = const [],
    this.pendingRoutes = const [],
    this.dnsName = '',
    this.username = '',
  });

  final int id;
  final String name;
  final String ipv4;
  final bool online;
  final DateTime? lastSeen;

  /// 这台发布并已批准的网段（OpenWrt）；主控给 null 时当空
  final List<String> routes;

  /// 发布了、还没批准的网段；主控给 null 时当空
  final List<String> pendingRoutes;

  /// 设备在喵窝里的 DNS 名（`名字.MagicDNS 后缀`）
  final String dnsName;

  /// 设备主人（只有 shared_devices 带：同网络里别人的设备）
  final String username;

  /// 「站点路由器」：访问范围是 sites 时共享列表里的条目只有已批准的网段，没有地址与 DNS 名（不给复制地址）
  bool get isSiteRouter => ipv4.isEmpty && dnsName.isEmpty && routes.isNotEmpty;

  static MeshDevice? parse(Object? o) {
    if (o is! Map) return null;
    final id = _int(o['id']);
    if (id == null) return null;
    final seen = DateTime.tryParse(o['last_seen']?.toString() ?? '');
    return MeshDevice(
      id: id,
      name: o['name']?.toString() ?? '#$id',
      ipv4: o['ipv4']?.toString() ?? '',
      online: o['online'] == true,
      // Headscale 没见过的设备给的是零值时间（0001-01-01）
      lastSeen: seen == null || seen.year < 2000 ? null : seen,
      routes: _strings(o['routes']),
      pendingRoutes: _strings(o['pending_routes']),
      dnsName: o['dns_name']?.toString() ?? '',
      username: o['username']?.toString() ?? '',
    );
  }
}

/// 本账号的站点（OpenWrt 开放的局域网）。
class MeshSite {
  const MeshSite({required this.id, required this.original, required this.advertised, this.mapped = false});

  final int id;
  final String original;

  /// 在喵窝里用的网段：原样开放 = original，映射 = 映射段
  final String advertised;
  final bool mapped;

  static MeshSite? parse(Object? o) {
    if (o is! Map) return null;
    final id = _int(o['id']);
    final original = o['original']?.toString() ?? '';
    if (id == null || original.isEmpty) return null;
    final advertised = o['advertised']?.toString() ?? '';
    return MeshSite(
      id: id,
      original: original,
      advertised: advertised.isEmpty ? original : advertised,
      mapped: o['mapped'] == true,
    );
  }
}

/// `mesh/devices` 的应答。
class MeshDeviceList {
  const MeshDeviceList({this.devices = const [], this.sites = const [], this.sharedDevices = const [], this.complete = true});

  final List<MeshDevice> devices;
  final List<MeshSite> sites;

  /// 同网络里别人的设备（加入了某位管理员的喵窝时；管理员本人这里是加入他的人的设备）。只读：
  /// 主控对它们的改名 / 删除回 404。独立喵窝 / 老主控没有这个字段 = 空
  final List<MeshDevice> sharedDevices;

  /// 主控完整给出了设备列表（Headscale 出错时主控仍回站点、设备不全，带 error）
  final bool complete;

  static MeshDeviceList parse(Map<String, dynamic> r) {
    final err = r['error']?.toString() ?? '';
    // 主控拿到站点、但 Headscale 那边出错时也回 devices / sites（带 error）：照样用
    if (err.isNotEmpty && r['devices'] == null && r['sites'] == null) throw PanelException(err);
    return MeshDeviceList(
      devices: [for (final d in (r['devices'] is List ? r['devices'] as List : const [])) ?MeshDevice.parse(d)],
      sites: [for (final s in (r['sites'] is List ? r['sites'] as List : const [])) ?MeshSite.parse(s)],
      sharedDevices: [for (final d in (r['shared_devices'] is List ? r['shared_devices'] as List : const [])) ?MeshDevice.parse(d)],
      complete: err.isEmpty,
    );
  }
}

/// `mesh/enroll` 的应答：一次性、10 分钟过期的入网 key 与控制地址。
class MeshEnrollment {
  const MeshEnrollment({required this.authKey, this.controlUrl = '', this.magicDns = '', this.sites = const []});

  final String authKey;
  final String controlUrl;
  final String magicDns;
  final List<MeshSite> sites;

  static MeshEnrollment parse(Map<String, dynamic> r) {
    final key = r['auth_key']?.toString() ?? '';
    if (key.isEmpty) throw PanelException(r['error']?.toString() ?? '主控没有给入网 key');
    return MeshEnrollment(
      authKey: key,
      controlUrl: r['control_url']?.toString() ?? '',
      magicDns: r['magic_dns']?.toString() ?? '',
      sites: [for (final s in (r['sites'] is List ? r['sites'] as List : const [])) ?MeshSite.parse(s)],
    );
  }
}

List<String> _strings(Object? v) => [
  for (final r in (v is List ? v : const []))
    if (r != null && r.toString().trim().isNotEmpty) r.toString().trim(),
];

int? _int(Object? v) => switch (v) {
  int i => i,
  num n => n.toInt(),
  String s => int.tryParse(s),
  _ => null,
};

/// 喵窝管理接口的出错（经加密 RPC，主控保留业务 HTTP 状态码）：[status] 是那个状态码，[message] 是主控给的说明。
class MeshApiException extends PanelException {
  const MeshApiException(this.status, super.message, {this.code = ''});

  final int status;

  /// 设备中继接口的错误码（`{"error": "invalid_port", "message": "…"}` 里的 error）；别的接口为空
  final String code;
}

/// 出错之后该怎么办（规格 A4）。
enum MeshErrorAction {
  /// 401：走登录续期（会话 token 失效）
  relogin,

  /// 403：重查 status（多半已被移出名单：not_admin → 隐藏入口、清掉共享设备）
  recheck,

  /// 409：重查 status，主控关了喵窝或设备数到了上限
  conflict,

  /// 429 / 503：稍后再试（退避）
  backoff,

  /// 502：主控暂时连不上组网服务，保留本机设备身份、不清状态
  unreachable,

  /// 其它（400 / 404 / 连不上主控…）：照主控给的说明
  other,
}

MeshErrorAction meshErrorAction(Object e) {
  final status = e is MeshApiException ? e.status : null;
  return switch (status) {
    401 => MeshErrorAction.relogin,
    403 => MeshErrorAction.recheck,
    409 => MeshErrorAction.conflict,
    429 || 503 => MeshErrorAction.backoff,
    502 => MeshErrorAction.unreachable,
    _ => MeshErrorAction.other,
  };
}

/// 出错时给人看的话。409 要先重查 status：[reason] = 重查后的原因码（disabled = 主控关了喵窝），
/// [deviceLimit] = 设备上限（拿不到时不写台数）；其它码不看这两项。
String meshErrorText(Object e, {String? reason, int? deviceLimit}) => switch (meshErrorAction(e)) {
  MeshErrorAction.relogin => '登录已过期，请重新登录',
  MeshErrorAction.recheck => reason == 'not_admin' ? '喵窝没有对这个账号开放，请联系管理员' : (e is PanelException ? e.message : e.toString()),
  MeshErrorAction.conflict => reason == 'disabled'
      ? '主控已关闭喵窝'
      : (deviceLimit != null && deviceLimit > 0 ? '设备数已达上限（$deviceLimit 台）' : '设备数已达上限'),
  MeshErrorAction.backoff => '主控忙，稍后再试',
  MeshErrorAction.unreachable => '主控暂时连不上组网服务，稍后再试',
  MeshErrorAction.other => e is PanelException ? e.message : e.toString(),
};

/// 429 / 503 之后隔多久再试：15 秒起、每次翻倍，最多 5 分钟（[failures] = 连续第几次，从 1 数）。
Duration meshBackoff(int failures) {
  final n = failures < 1 ? 1 : (failures > 6 ? 6 : failures);
  final d = Duration(seconds: 15 * (1 << (n - 1)));
  return d > const Duration(minutes: 5) ? const Duration(minutes: 5) : d;
}

/// 喵窝的主控接口（都经加密通道、只认名单里的账号）。HTTP 状态码不是 2xx 时抛 [MeshApiException]
/// （status 接口不在名单里时也回 200，按 available / reason 判断）；200 但带 `{"error": …}` 时抛 [PanelException]。
extension MeshPanelApi on PanelClient {
  Future<Map<String, dynamic>> _meshRpc(String path, {String method = 'POST', Map<String, dynamic> payload = const {}, required String token}) async {
    final r = await rpcWithStatus(path, method: method, payload: payload, token: token);
    if (r.status >= 400) {
      final err = r.body['error']?.toString() ?? '';
      final message = r.body['message']?.toString() ?? '';
      // 设备中继接口：error 是错误码、message 是中文提示；以前的接口 error 本身就是提示
      final coded = message.isNotEmpty && RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(err);
      final msg = coded ? message : (err.isNotEmpty ? err : message);
      throw MeshApiException(r.status, msg.isEmpty ? '主控回 HTTP ${r.status}' : msg, code: coded ? err : '');
    }
    return r.body;
  }

  Future<MeshPanelStatus> meshStatus(String token) async =>
      MeshPanelStatus.parse(await _meshRpc('/user/mesh/status', method: 'GET', token: token));

  Future<MeshDeviceList> meshDevices(String token) async =>
      MeshDeviceList.parse(await _meshRpc('/user/mesh/devices', method: 'GET', token: token));

  /// 申请一把一次性入网 key。[previousNodeId]：这台设备上一次在主控里的编号，主控先删掉它再签新 key
  Future<MeshEnrollment> meshEnroll(
    String token, {
    required String hostname,
    required String os,
    required String version,
    int? previousNodeId,
  }) async => MeshEnrollment.parse(
    await _meshRpc(
      '/user/mesh/enroll',
      token: token,
      payload: {
        'hostname': hostname,
        'os': os,
        'client': 'meowx',
        'version': version,
        'previous_node_id': ?previousNodeId,
      },
    ),
  );

  /// 上报本机到各对端的路径（每台设备 5 秒最多一次，超了回 429）。[peers] 是 [meshPathReportPeers] 算出来的
  Future<void> meshReportPaths(String token, {required int deviceId, required List<Map<String, dynamic>> peers}) async {
    await _meshRpc('/user/mesh/paths', token: token, payload: {'device_id': deviceId, 'peers': peers});
  }

  /// 主控汇总的本账号所有设备的连接与可见的中继设备
  Future<MeshPaths> meshPaths(String token) async =>
      MeshPaths.parse(await _meshRpc('/user/mesh/paths', method: 'GET', token: token));

  /// 本账号配置过中继或上报过中继能力的设备
  Future<List<MeshRelayConfig>> meshRelays(String token) async {
    final r = await _meshRpc('/user/mesh/relay', method: 'GET', token: token);
    return [for (final x in (r['relays'] is List ? r['relays'] as List : const [])) ?MeshRelayConfig.parse(x)];
  }

  /// 保存一台设备的中继配置（设备按主控的配置开关中继）
  Future<MeshRelayConfig> meshSetRelay(
    String token,
    int id, {
    required bool enabled,
    int port = 40000,
    List<String> staticEndpoints = const [],
    String ddnsHost = '',
    String share = 'self',
  }) async {
    final r = await _meshRpc(
      '/user/mesh/devices/$id/relay',
      method: 'PUT',
      token: token,
      payload: {
        'enabled': enabled,
        'port': port,
        'static_endpoints': staticEndpoints,
        'ddns_host': ddnsHost,
        'share': share,
      },
    );
    final c = MeshRelayConfig.parse(r);
    if (c == null) throw PanelException(r['error']?.toString() ?? '主控没有回中继配置');
    return c;
  }

  /// 从主控删掉一台设备（退出喵窝用）
  Future<void> meshDeleteDevice(String token, int id) async {
    final r = await _meshRpc('/user/mesh/devices/$id', method: 'DELETE', token: token);
    final err = r['error']?.toString() ?? '';
    if (err.isNotEmpty) throw PanelException(err);
  }
}
