import 'package:meowx/meowx/state/node_identity.dart';
import 'package:flutter_test/flutter_test.dart';

// 节点标识与 MeowX（Swift）的 OutboundManager.nodeIdentities 逐字一致。期望值是拿同样的 YAML 跑 Swift 实现
// （ConfigLoader.load + OutboundManager.nodeIdentities，miaomiaowuC 的 MiaomiaowuCore）得到的，原样抄在这里。
// 前四组夹具同 Swift 的 SelectionScopeTests.nodeIdentities / sharedEntryIdentities。

String _shared(String suffix, {String extra = ''}) => '''
proxies:
  - {name: 香港 A$suffix, type: vless, server: relay.example, port: 443, uuid: 11111111-1111-1111-1111-111111111111}
  - {name: 香港 B$suffix, type: vless, server: relay.example, port: 443, uuid: 22222222-2222-2222-2222-222222222222}
  - {name: 日本$suffix, type: miu, server: relay.example, port: 8443, psk: jp-secret}
  - {name: 美国$suffix, type: miu, server: relay.example, port: 8443, psk: us-secret}
${extra}rules:
  - MATCH,DIRECT
''';

void main() {
  test('类型|服务器|端口；同入口、凭据也一样（靠 SNI 分）的几个只能带名字', () {
    const yaml = '''
proxies:
  - {name: A 剩余 80G, type: trojan, server: HK.example, port: 443, password: p}
  - {name: B, type: trojan, server: sni.example, port: 443, password: p, sni: b.example}
  - {name: C, type: trojan, server: sni.example, port: 443, password: p, sni: c.example}
rules:
  - MATCH,DIRECT
''';
    expect(nodeIdentitiesOfYaml(yaml), {
      'A 剩余 80G': 'trojan|hk.example|443',
      'B': 'trojan|sni.example|443|B',
      'C': 'trojan|sni.example|443|C',
    });
  });

  test('几个节点共用一个入口、靠各自的凭据区分：带凭据摘要（不带明文），改了名标识不变', () {
    const expected = {
      '香港 A': 'vless|relay.example|443|k304c3bca',
      '香港 B': 'vless|relay.example|443|kf2873a6c',
      '日本': 'miu|relay.example|8443|k631f755a',
      '美国': 'miu|relay.example|8443|k807e51a5',
    };
    for (final suffix in [' 剩余 80G', ' 剩余 79G']) {
      expect(nodeIdentitiesOfYaml(_shared(suffix)), {
        for (final entry in expected.entries) '${entry.key}$suffix': entry.value,
      });
    }
    for (final key in nodeIdentitiesOfYaml(_shared('')).values) {
      for (final secret in ['11111111', '22222222', 'jp-secret', 'us-secret']) {
        expect(key.contains(secret), isFalse);
      }
    }
    // 同入口里多出一个凭据重复的：只有这两个退回带名字，其余不受影响
    expect(
      nodeIdentitiesOfYaml(_shared('', extra: '  - {name: 日本 2, type: miu, server: relay.example, port: 8443, psk: jp-secret}\n')),
      {
        '日本': 'miu|relay.example|8443|日本',
        '日本 2': 'miu|relay.example|8443|日本 2',
        '美国': 'miu|relay.example|8443|k807e51a5',
        '香港 A': 'vless|relay.example|443|k304c3bca',
        '香港 B': 'vless|relay.example|443|kf2873a6c',
      },
    );
  });

  test('端口范围原样写、没写端口为 0、各协议的凭据字段（含 pre-shared-key 旧写法、auth-key、数字密码）、没有凭据的带名字', () {
    const yaml = '''
proxies:
  - {name: 米1, type: mieru, server: m.example, port-range: 2090-2099, username: u, password: p, transport: TCP}
  - {name: 米2, type: mieru, server: m.example, port-range: 2090-2099, username: u2, password: p, transport: TCP}
  - {name: 跳, type: hysteria2, server: H.example, ports: 443-450, password: x}
  - {name: WG1, type: wireguard, server: wg.example, port: 51820, private-key: a, public-key: b, pre-shared-key: c, ip: 10.0.0.2}
  - {name: WG2, type: wireguard, server: wg.example, port: 51820, private-key: a, public-key: b, preshared-key: d, ip: 10.0.0.3}
  - {name: 数字, type: ss, server: N.example, port: 8388, cipher: aes-128-gcm, password: 123456}
  - {name: 数字2, type: ss, server: n.example, port: 8388, cipher: aes-128-gcm, password: '654321'}
  - {name: 组网1, type: tailscale, auth-key: k1}
  - {name: 组网2, type: tailscale, auth-key: k2}
  - {name: 同一个, type: vmess, server: v.example, port: 443, uuid: 33333333-3333-3333-3333-333333333333, alterId: 0, cipher: auto}
  - {name: 同一个 2, type: vmess, server: v.example, port: 443, uuid: 33333333-3333-3333-3333-333333333333, alterId: 0, cipher: auto}
  - {name: 无凭据1, type: socks5, server: s.example, port: 1080}
  - {name: 无凭据2, type: socks5, server: s.example, port: 1080}
rules:
  - MATCH,DIRECT
''';
    expect(nodeIdentitiesOfYaml(yaml), {
      'WG1': 'wireguard|wg.example|51820|k4bfcea0d',
      'WG2': 'wireguard|wg.example|51820|kce9cc701',
      '同一个': 'vmess|v.example|443|同一个',
      '同一个 2': 'vmess|v.example|443|同一个 2',
      '数字': 'ss|n.example|8388|k449a5f06',
      '数字2': 'ss|n.example|8388|k6d6c37fe',
      '无凭据1': 'socks5|s.example|1080|无凭据1',
      '无凭据2': 'socks5|s.example|1080|无凭据2',
      '米1': 'mieru|m.example|2090-2099|k806ab655',
      '米2': 'mieru|m.example|2090-2099|k7ab30b50',
      '组网1': 'tailscale||0|k80c05c68',
      '组网2': 'tailscale||0|k19bddf3c',
      '跳': 'hysteria2|h.example|0',
    });
  });

  test('运行配置里的节点（已解析成 Map）：与从 YAML 算的一样；解析不了 / 没有 proxies 时为空', () {
    final fromMaps = nodeIdentities([
      {'name': '甲', 'type': 'vless', 'server': 'relay.example', 'port': 443, 'uuid': '11111111-1111-1111-1111-111111111111'},
      {'name': '乙', 'type': 'vless', 'server': 'relay.example', 'port': '443', 'uuid': '22222222-2222-2222-2222-222222222222'},
      {'type': 'ss', 'server': 'x', 'port': 1},
      'not a map',
    ]);
    expect(fromMaps, {'甲': 'vless|relay.example|443|k304c3bca', '乙': 'vless|relay.example|443|kf2873a6c'});
    expect(nodeIdentitiesOfYaml('not: [yaml'), isEmpty);
    expect(nodeIdentitiesOfYaml('rules: []'), isEmpty);
  });

  test('从运行配置记下标识：节点没变不通知', () {
    var notified = 0;
    void listener() => notified++;
    localNodeIdentities.addListener(listener);
    addTearDown(() => localNodeIdentities.removeListener(listener));
    final config = <String, dynamic>{
      'proxies': [
        {'name': '香港', 'type': 'ss', 'server': 'hk.example', 'port': 443, 'password': 'p'},
      ],
    };
    captureNodeIdentities(config);
    captureNodeIdentities(config);
    expect(localNodeIdentities.value, {'香港': 'ss|hk.example|443'});
    expect(notified, 1);
  });
}
