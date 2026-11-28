import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/panel/mesh.dart';
import 'package:meowx/meowx/state/mesh_paths.dart';
import 'package:meowx/meowx/state/tailscale_status.dart';

/// 喵窝设备中继：路径判定 / 上报 / 显示（MeowX Design/mesh-peer-relay.md §2，主控接口稿 MEOWX_MESH_PEER_RELAY_API）。
/// 定时间隔缩到几十毫秒，用真实时钟跑（fake_async 不是直接依赖）。
final _now = DateTime.utc(2026, 11, 28, 10);

TsPeer _peer(
  String ip, {
  String peerRelay = '',
  String curAddr = '',
  String relay = '',
  int? rx,
  int? tx,
  DateTime? handshake,
  int? id,
}) => TsPeer(
  id: id,
  name: ip,
  addresses: [ip, 'fd7a:115c:a1e0::1'],
  active: true,
  online: true,
  peerRelay: peerRelay,
  curAddr: curAddr,
  relay: relay,
  rxBytes: rx,
  txBytes: tx,
  lastHandshake: handshake,
);

TsStatus _status(List<TsPeer> peers) => TsStatus(state: 'Running', self: const TsPeer(id: 12, name: 'me'), peers: peers);

void main() {
  group('内核状态', () {
    test('peerRelay / 计数 / 握手时间解析出来；路径文字先看设备中继', () {
      final st = TsStatus.parse({
        'state': 'Running',
        'peers': [
          {
            'id': 3,
            'name': 'po0',
            'addresses': ['100.64.0.21'],
            'active': true,
            'peerRelay': '203.0.113.7:40000:vni:12345',
            'relay': 'meowx-7',
            'rxBytes': 4200000,
            'txBytes': 980000,
            'lastHandshake': '2026-11-28T10:00:00Z',
          },
          {'id': 4, 'name': 'old', 'active': true, 'relay': '7'},
        ],
      })!;
      final p = st.peers.first;
      expect(p.peerRelay, '203.0.113.7:40000:vni:12345');
      expect((p.rxBytes, p.txBytes), (4200000, 980000));
      expect(p.lastHandshake, DateTime.utc(2026, 11, 28, 10));
      expect(p.pathText, '经设备中继');
      // 旧内核没有这些字段
      expect((st.peers[1].rxBytes, st.peers[1].lastHandshake, st.peers[1].peerRelay), (null, null, ''));
      expect(st.peers[1].pathText, '经中继服务器 7');
      // 内核认出中继设备名：写名字（MagicDNS 名去掉后缀）、不写 IP
      final named = TsPeer.parse({'name': 'po0', 'peerRelay': '49.77.52.25:40000:vni:3', 'peerRelayVia': 'qwrt.mesh.example.', 'peerRelayLatencyMs': 23})!;
      expect((named.pathText, named.peerRelayLatencyMs), ('经 qwrt 中继', 23));
    });
  });

  group('路径判定（§2.2）', () {
    test('按顺序：设备中继 > 直连 > 中继服务器；都没有不报', () {
      expect(meshLocalPath(_peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:1', curAddr: '1.2.3.4:5', relay: 'meowx-7'))!.path, 'peer_relay');
      expect(meshLocalPath(_peer('100.64.0.21', curAddr: '198.51.100.9:41641', relay: 'meowx-7'))!.path, 'direct');
      expect(meshLocalPath(_peer('100.64.0.21', relay: 'meowx-7-alt'))!.value, 'meowx-7-alt');
      expect(meshLocalPath(_peer('100.64.0.21')), isNull);
      expect(meshRelayAddr('[2001:db8::7]:40000:vni:9'), '[2001:db8::7]:40000');
      expect(meshRelayAddr('203.0.113.7:40000'), '203.0.113.7:40000');
    });

    test('上报内容：近 5 分钟握手过，或收发字节和上次上报时不一样；字段照接口稿', () {
      final st = _status([
        _peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:12345', rx: 4200000, tx: 980000, handshake: _now.subtract(const Duration(seconds: 30))),
        _peer('100.64.0.30', curAddr: '198.51.100.9:41641', rx: 1000, tx: 2000, handshake: _now.subtract(const Duration(minutes: 20))),
        _peer('100.64.0.31', relay: 'meowx-7-alt', rx: 300, tx: 500, handshake: _now.subtract(const Duration(minutes: 20))),
        _peer('100.64.0.32', rx: 9, tx: 9, handshake: _now), // 没有路径：不报
      ]);
      // 100.64.0.30 的字节比上次多；100.64.0.31 没变、握手也旧了：不报
      final peers = meshPathReportPeers(st, {'100.64.0.30': 2000, '100.64.0.31': 800}, _now);
      expect(peers, [
        {
          'ip': '100.64.0.21',
          'path': 'peer_relay',
          'peer_relay': '203.0.113.7:40000:vni:12345',
          'rx_bytes': 4200000,
          'tx_bytes': 980000,
          'last_handshake': '2026-11-28T09:59:30.000Z',
        },
        {
          'ip': '100.64.0.30',
          'path': 'direct',
          'endpoint': '198.51.100.9:41641',
          'rx_bytes': 1000,
          'tx_bytes': 2000,
          'last_handshake': '2026-11-28T09:40:00.000Z',
        },
      ]);
      // 没有基线（刚启动）时只看握手
      expect(meshPathReportPeers(st, const {}, _now).map((p) => p['ip']), ['100.64.0.21']);
      expect(meshTrafficBaseline(st), {'100.64.0.21': 5180000, '100.64.0.30': 3000, '100.64.0.31': 800, '100.64.0.32': 18});
    });

    test('路径变化：换了路或新出现一个有路径的对端；对端闲下来路径消失不算', () {
      final a = meshPathSignature(_status([_peer('100.64.0.21', relay: 'meowx-7')]));
      expect(meshPathChanged(a, meshPathSignature(_status([_peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:1')]))), isTrue);
      expect(meshPathChanged(a, meshPathSignature(_status([_peer('100.64.0.21', relay: 'meowx-7-alt')]))), isTrue);
      expect(meshPathChanged(a, meshPathSignature(_status([_peer('100.64.0.21', relay: 'meowx-7'), _peer('100.64.0.30', curAddr: '1.2.3.4:5')]))), isTrue);
      expect(meshPathChanged(a, meshPathSignature(_status([]))), isFalse);
      // 直连换端口不算
      final d = meshPathSignature(_status([_peer('100.64.0.21', curAddr: '1.2.3.4:5')]));
      expect(meshPathChanged(d, meshPathSignature(_status([_peer('100.64.0.21', curAddr: '1.2.3.4:6')]))), isFalse);
      // 设备中继只看 ip:port，不看 VNI
      final r = meshPathSignature(_status([_peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:1')]));
      expect(meshPathChanged(r, meshPathSignature(_status([_peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:2')]))), isFalse);
    });
  });

  group('上报器（§2.3）', () {
    late _Harness h;
    tearDown(() => h.reporter.stop());

    test('打开就报一次、之后每轮一次；关掉就停', () async {
      h = _Harness();
      h.reporter.sync();
      await h.settle();
      expect(h.sends.length, 1);
      expect(h.sends.single.$1, 12);
      expect(h.sends.single.$2.single['ip'], '100.64.0.21');
      await Future<void>.delayed(const Duration(milliseconds: 260));
      expect(h.sends.length, greaterThanOrEqualTo(3));
      h.enabled = false;
      h.reporter.sync();
      final n = h.sends.length;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(h.sends.length, n);
      expect(h.reporter.isWatching, isFalse);
    });

    test('没有活动对端：只在从有到无那一次报空列表，之后不发', () async {
      h = _Harness();
      h.reporter.sync();
      await h.settle();
      expect(h.sends.single.$2, isNotEmpty);
      h.status = _status([]);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(h.sends.where((s) => s.$2.isEmpty).length, 1);
      expect(h.sends.length, 2);
      // 又有了活动对端：照常报
      h.status = h.active;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(h.sends.last.$2, isNotEmpty);
    });

    test('一直没有活动对端：一次都不发', () async {
      h = _Harness()..status = _status([_peer('100.64.0.21', relay: 'meowx-7', handshake: DateTime.now().subtract(const Duration(hours: 1)))]);
      h.reporter.sync();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(h.sends, isEmpty);
    });

    test('路径变化后防抖补报，两次至少隔最小间隔', () async {
      h = _Harness(interval: const Duration(seconds: 30), minGap: const Duration(milliseconds: 150));
      h.reporter.sync();
      await h.settle();
      expect(h.sends.length, 1);
      final first = DateTime.now();
      h.status = _status([_peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:1', handshake: DateTime.now())]);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(h.sends.length, 2);
      expect(h.sends.last.$2.single['path'], 'peer_relay');
      expect(h.sentAt.last.difference(h.sentAt.first), greaterThanOrEqualTo(const Duration(milliseconds: 140)));
      expect(h.sentAt.last.difference(first), greaterThan(Duration.zero));
      // 没再变化：不再补报
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(h.sends.length, 2);
    });

    test('失败不重试、不积压：采样不会因为上次没报成功而反复补报；下一轮报新状态', () async {
      h = _Harness(interval: const Duration(milliseconds: 300))..fail = Exception('offline');
      h.reporter.sync();
      await h.settle();
      expect(h.sends.length, 1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(h.sends.length, 1);
      h.fail = null;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(h.sends.length, 2);
    });

    test('429 跳过这一轮；404（主控没有这个接口）一段时间内不再报；device_not_found 不算', () async {
      h = _Harness(interval: const Duration(milliseconds: 60), unsupportedFor: const Duration(milliseconds: 250))
        ..fail = const MeshApiException(429, '慢点', code: 'rate_limited');
      h.reporter.sync();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(h.sends.length, greaterThanOrEqualTo(2));
      h.fail = const MeshApiException(404, 'not found');
      final n = h.sends.length;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(h.sends.length, n + 1);
      expect(h.logs.last, contains('1 小时后再试'));
      h.fail = null;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(h.sends.length, greaterThan(n + 1));
      h.fail = const MeshApiException(404, '设备不存在', code: 'device_not_found');
      final m = h.sends.length;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(h.sends.length, greaterThan(m + 1));
    });

    test('回到前台补报一次；还没开始（关着）时不报', () async {
      h = _Harness(interval: const Duration(seconds: 30));
      h.reporter.onForeground();
      await h.settle();
      expect(h.sends, isEmpty);
      h.reporter.sync();
      await h.settle();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      h.reporter.onForeground();
      await h.settle();
      expect(h.sends.length, 2);
    });

    test('拿不到本机编号用内核 self.id；内核没在跑不报', () async {
      h = _Harness()..deviceId = null;
      h.reporter.sync();
      await h.settle();
      expect(h.sends.single.$1, 12);
      h.reporter.stop();
      h = _Harness()..status = const TsStatus(state: 'NeedsLogin');
      h.reporter.sync();
      await h.settle();
      expect(h.sends, isEmpty);
    });
  });

  group('显示（§2.4）', () {
    MeshLinkEnd dev(int id, String ip, [String name = '']) => MeshLinkEnd(type: 'device', id: id, name: name, ip: ip);
    final paths = MeshPaths.parse({
      'links': [
        {
          'a': {'type': 'device', 'id': 12, 'name': 'iphone', 'ip': '100.64.0.5'},
          'b': {'type': 'device', 'id': 7, 'name': 'po0', 'ip': '100.64.0.21'},
          'path': 'peer_relay',
          'via': {'device_id': 15, 'name': 'home-openwrt', 'owner': 'self'},
          'via_addr': '203.0.113.7:40000',
          'reported_by': 'both',
          'reported_at': '2026-11-28T10:00:00Z',
          'stale': false,
        },
        {
          'a': {'type': 'device', 'id': 9, 'name': 'tokyo', 'ip': '100.64.0.25'},
          'b': {'type': 'device', 'id': 12, 'name': 'iphone', 'ip': '100.64.0.5'},
          'path': 'derp',
          'derp': {'region_code': 'meowx-3', 'server_id': 3, 'name': 'hkaliyun'},
          'reported_by': 'a',
          'reported_at': '2026-11-28T09:50:00Z',
          'stale': true,
        },
        {'a': {'type': 'device', 'id': 12}, 'b': {'type': 'device', 'id': 30}, 'path': 'unknown'},
      ],
    });

    test('links 解析：认不出的 path 丢掉；本机在 a 或 b 都能找到另一端', () {
      expect(paths.links.length, 2);
      expect(paths.links.first.otherEnd(deviceId: 12)!.id, 7);
      expect(paths.links[1].otherEnd(ip: '100.64.0.5')!.id, 9);
      expect(paths.links.first.otherEnd(deviceId: 99), isNull);
      expect(dev(1, 'x').isDevice, isTrue);
    });

    test('本机实时状态为准，中继设备名从主控补全', () {
      final l = meshPathLabel(
        local: _peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:12345'),
        paths: paths,
        deviceId: 7,
        selfId: 12,
      )!;
      expect((l.text, l.stale), ('经 home-openwrt 中继', false));
      // 本机认得出的名字优先于主控的
      final local = _peer('100.64.0.21', peerRelay: '203.0.113.7:40000:vni:12345');
      final mine = TsPeer(name: local.name, addresses: local.addresses, active: true, peerRelay: local.peerRelay, peerRelayVia: 'qwrt');
      expect(meshPathLabel(local: mine, paths: paths, deviceId: 7, selfId: 12)!.text, '经 qwrt 中继');
      // 主控说的是中继、本机实时是直连：显示直连
      expect(meshPathLabel(local: _peer('100.64.0.21', curAddr: '1.2.3.4:5'), paths: paths, deviceId: 7, selfId: 12)!.text, '直连');
      // 对不上名字：不带名字
      expect(meshPathLabel(local: _peer('100.64.0.21', peerRelay: '192.0.2.1:41641:vni:3'), paths: paths, deviceId: 7, selfId: 12)!.text, '经设备中继');
      // 经中继服务器：区域代码对出服务器名；对不上用区域代码
      expect(meshPathLabel(local: _peer('100.64.0.25', relay: 'meowx-3'), paths: paths, deviceId: 9, selfId: 12)!.text, '经中继服务器 hkaliyun');
      expect(meshPathLabel(local: _peer('100.64.0.25', relay: 'meowx-8'), paths: paths, deviceId: 9, selfId: 12)!.text, '经中继服务器 meowx-8');
    });

    test('本机内核里没有这条路：按主控的 links，过期的标出来；都没有返回 null', () {
      final l = meshPathLabel(paths: paths, deviceId: 9, selfId: 12)!;
      expect((l.text, l.stale, l.at), ('经中继服务器 hkaliyun', true, DateTime.utc(2026, 11, 28, 9, 50)));
      expect(meshPathLabel(local: _peer('100.64.0.21'), paths: paths, deviceId: 7, selfId: 12)!.text, '经 home-openwrt 中继');
      expect(meshPathLabel(paths: paths, deviceId: 30, selfId: 12), isNull);
      expect(meshPathLabel(deviceId: 7), isNull);
    });

    test('他人的中继加「（他人的）」；主控对不上是哪台时显示 via_addr', () {
      final other = MeshPaths.parse({
        'links': [
          {
            'a': {'type': 'device', 'id': 12, 'ip': '100.64.0.5'},
            'b': {'type': 'server', 'id': 7, 'ip': '100.64.0.21'},
            'path': 'peer_relay',
            'via': {'device_id': 15, 'name': 'bob-nas', 'owner': 'other'},
            'via_addr': '203.0.113.7:40000',
          },
          {
            'a': {'type': 'device', 'id': 12, 'ip': '100.64.0.5'},
            'b': {'type': 'device', 'id': 8, 'ip': '100.64.0.8'},
            'path': 'peer_relay',
            'via_addr': '198.51.100.2:40000',
          },
        ],
      });
      expect(meshPathLabel(paths: other, deviceId: 0, deviceIp: '100.64.0.21', selfId: 12)!.text, '经 bob-nas（他人的） 中继');
      // 主控对不上是哪台：只写「经设备中继」，不写 IP
      expect(meshPathLabel(paths: other, deviceId: 8, selfId: 12)!.text, '经设备中继');
    });
  });

  group('节点喵窝小标的链路气泡', () {
    final paths = MeshPaths.parse({
      'links': [
        {
          'a': {'type': 'device', 'id': 12, 'ip': '100.64.0.5'},
          'b': {'type': 'server', 'id': 7, 'name': 'po0', 'ip': '100.64.0.21'},
          'path': 'peer_relay',
          'via': {'device_id': 15, 'name': 'qwrt', 'owner': 'self'},
          'via_addr': '49.77.52.25:40000',
        },
        {
          'a': {'type': 'device', 'id': 12, 'ip': '100.64.0.5'},
          'b': {'type': 'server', 'id': 9, 'name': 'tokyo', 'ip': '100.64.0.25'},
          'path': 'derp',
          'derp': {'region_code': 'meowx-3', 'name': 'hkaliyun'},
          'stale': true,
          'reported_at': '2026-11-28T09:50:00Z',
        },
      ],
    });
    MeshViaInfo info(TsPeer? peer, {String ip = '100.64.0.21', bool on = true}) => meshViaInfo(
      serverIp: ip,
      meshOn: on,
      engine: _status([?peer]),
      paths: paths,
      servers: const [MeshServer(name: '华东 PO0', meshIp: '100.64.0.21')],
      selfId: 12,
      selfIp: '100.64.0.5',
      now: _now,
    );

    test('经设备中继：名字大字、中继地址去掉 VNI、往返时延；本机认得出时不补主控记录', () {
      final p = TsPeer(name: 'po0', addresses: const ['100.64.0.21'], active: true, peerRelay: '49.77.52.25:40000:vni:12345', peerRelayVia: 'qwrt', peerRelayLatencyMs: 23);
      final i = info(p);
      expect((i.target, i.ip, i.kind, i.path), ('华东 PO0', '100.64.0.21', MeshViaKind.relay, '经 qwrt 中继'));
      expect(i.details, ['中继地址 49.77.52.25:40000', '经中继往返 23 ms']);
      expect(i.panel, isNull);
      // 本机认不出、主控认得出：大字用主控的名字，再补一行主控记录
      final j = info(TsPeer(name: 'po0', addresses: const ['100.64.0.21'], active: true, peerRelay: '49.77.52.25:40000:vni:12345'));
      expect((j.path, j.panel), ('经 qwrt 中继', '主控记录：经 qwrt 中继'));
    });

    test('直连 / 经中继服务器 / 空闲 / 没连着', () {
      final d = info(_peer('100.64.0.21', curAddr: '198.51.100.9:41641'));
      expect((d.kind, d.path), (MeshViaKind.direct, '直连'));
      expect(d.details, ['对端地址 198.51.100.9:41641']);
      final r = info(_peer('100.64.0.25', relay: 'meowx-3'), ip: '100.64.0.25');
      expect((r.kind, r.path), (MeshViaKind.derp, '经中继服务器 hkaliyun'));
      expect(r.details, ['中继服务器区域 meowx-3']);
      expect(r.panel, '主控记录：经中继服务器 hkaliyun · 10 分钟前');
      expect(r.target, 'tokyo');
      final idle = info(const TsPeer(name: 'po0', addresses: ['100.64.0.21']));
      expect((idle.kind, idle.path), (MeshViaKind.idle, '空闲：最近没有往它发过包'));
      expect(idle.details, ['有流量时先经中继服务器，同时尝试直连或设备中继']);
      expect(idle.panel, '主控记录：经 qwrt 中继');
      expect(info(null).path, '喵窝设备列表里没有这台服务器');
      expect(info(_peer('100.64.0.21', curAddr: '1.2.3.4:5'), on: false).kind, MeshViaKind.unavailable);
      expect(meshViaInfo(meshOn: true).target, '?');
    });
  });

  group('中继设置', () {
    test('端口：空 = 40000，1024–65535', () {
      expect(parseMeshRelayPort('').port, 40000);
      expect(parseMeshRelayPort(' 41000 ').port, 41000);
      for (final bad in ['0', '1023', '65536', 'x']) {
        expect(parseMeshRelayPort(bad).error, isNotNull, reason: bad);
      }
    });

    test('静态地址：IP:端口、IPv6 加方括号、最多 4 个', () {
      expect(parseMeshStaticEndpoints('203.0.113.7:40000\n[2001:db8::7]:40000').endpoints, ['203.0.113.7:40000', '[2001:db8::7]:40000']);
      expect(parseMeshStaticEndpoints('').endpoints, isEmpty);
      expect(parseMeshStaticEndpoints('1.1.1.1:1, 1.1.1.2:1 1.1.1.3:1，1.1.1.4:1').endpoints.length, 4);
      expect(parseMeshStaticEndpoints('1.1.1.1:1 1.1.1.2:1 1.1.1.3:1 1.1.1.4:1 1.1.1.5:1').error, contains('最多 4 个'));
      for (final bad in ['2001:db8::7:40000', 'home.example.com:40000', '1.2.3.4', '1.2.3.4:0', '300.1.1.1:5']) {
        expect(parseMeshStaticEndpoints(bad).error, isNotNull, reason: bad);
      }
    });

    test('状态文字：pending 超过 3 分钟提示设备没响应，带上 message', () {
      final saved = _now.subtract(const Duration(minutes: 4));
      expect(meshRelayStateText('pending', pendingSince: saved, now: _now), '设备未响应，确认已安装新版 MeowX 并在线');
      expect(meshRelayStateText('pending', pendingSince: _now, now: _now), '等待设备响应');
      expect(meshRelayStateText('version_too_old', message: '当前 1.80.2'), 'tailscale 版本太旧：当前 1.80.2');
      expect(meshRelayStateText('active'), '中继中');
    });
  });

  group('主控应答', () {
    test('status 的 device_relay：旧主控没有 = null；不可用时不看', () {
      final s = MeshPanelStatus.parse({
        'available': true,
        'device_relay': {'enabled': true, 'min_version': '1.86.0', 'can_share': false},
      });
      expect((s.deviceRelay!.enabled, s.deviceRelay!.minVersion, s.deviceRelay!.canShare), (true, '1.86.0', false));
      expect(MeshPanelStatus.parse({'available': true}).deviceRelay, isNull);
      expect(MeshPanelStatus.parse({'available': false, 'reason': 'disabled', 'device_relay': {'enabled': true}}).deviceRelay, isNull);
    });

    test('relays 与会话；中继配置', () {
      final p = MeshPaths.parse({
        'relays': [
          {
            'device_id': 15,
            'name': 'home-openwrt',
            'owner': 'self',
            'share': 'self',
            'state': 'active',
            'port': 40000,
            'sessions': [
              {
                'vni': 12345,
                'a': {'type': 'device', 'id': 12, 'name': 'iphone'},
                'b': {'type': 'other'},
                'bytes': 5180000,
                'since': '2026-11-28T09:40:00Z',
              },
            ],
            'unmatched_sessions': 2,
          },
          {'device_id': 21, 'name': 'bob-nas', 'owner': 'other', 'state': 'active'},
          {'name': 'no-id'},
        ],
      });
      expect(p.relays.length, 2);
      final r = p.relays.first;
      expect((r.mine, r.port, r.unmatchedSessions), (true, 40000, 2));
      expect((r.sessions.single.vni, r.sessions.single.bytes, r.sessions.single.b.type), (12345, 5180000, 'other'));
      expect(p.relays[1].mine, isFalse);
      final c = MeshRelayConfig.parse({
        'device_id': 15,
        'enabled': true,
        'port': 40000,
        'static_endpoints': ['203.0.113.7:40000'],
        'ddns_host': 'home.example.com',
        'share': 'self',
        'state': 'pending',
        'capable': true,
        'tailscale_version': '1.104.5',
        'reported_at': '2026-11-28T10:00:00Z',
      })!;
      expect((c.enabled, c.ddnsHost, c.state, c.capable, c.tailscaleVersion), (true, 'home.example.com', 'pending', true, '1.104.5'));
      expect(c.staticEndpoints, ['203.0.113.7:40000']);
      expect(MeshRelayConfig.parse({'enabled': true}), isNull);
      expect(MeshRelayConfig.parse({'device_id': 1})!.port, 40000);
    });
  });
}

/// 假依赖：内核状态、发送（记下每次的设备编号与内容）、网络变化
class _Harness {
  _Harness({
    Duration interval = const Duration(milliseconds: 100),
    Duration minGap = const Duration(milliseconds: 20),
    Duration unsupportedFor = const Duration(hours: 1),
  }) {
    status = active;
    reporter = MeshPathReporter(
      enabled: () => enabled,
      status: () async => status,
      deviceId: () => deviceId,
      send: (id, peers) async {
        sends.add((id, peers));
        sentAt.add(DateTime.now());
        if (fail case final e?) throw e;
      },
      connectivity: () => conn.stream,
      log: logs.add,
      interval: interval,
      sample: const Duration(milliseconds: 20),
      debounce: const Duration(milliseconds: 30),
      minGap: minGap,
      unsupportedFor: unsupportedFor,
      now: () => DateTime.now(),
    );
  }

  late final MeshPathReporter reporter;
  final TsStatus active = _status([_peer('100.64.0.21', relay: 'meowx-7', rx: 1, tx: 1, handshake: DateTime.now())]);
  late TsStatus? status;
  bool enabled = true;
  int? deviceId = 12;
  Object? fail;
  final sends = <(int, List<Map<String, dynamic>>)>[];
  final sentAt = <DateTime>[];
  final logs = <String>[];
  final conn = StreamController<List<ConnectivityResult>>.broadcast();

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 10));
}
