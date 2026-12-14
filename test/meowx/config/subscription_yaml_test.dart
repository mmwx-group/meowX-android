import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/common/task.dart';
import 'package:meowx/common/utils.dart';
import 'package:meowx/meowx/config/subscription_headers.dart';
import 'package:meowx/meowx/config/subscription_yaml.dart';
import 'package:meowx/meowx/state/node_identity.dart';
import 'package:yaml/yaml.dart';

String _fixture(String name) => File('test/meowx/fixtures/yaml_anchors/$name.yaml').readAsStringSync();

void main() {
  final subscription = _fixture('subscription');

  test('订阅下载和校验前的文本修补保留锚点、别名、合并键', () async {
    for (final name in ['subscription', 'node_merges', 'list_alias', 'root_merge']) {
      final source = _fixture(name);
      final bytes = await fetchClashSubscription((ua) async {
        expect(ua, isNull);
        return utf8.encode(source);
      }, (bytes) => bytes);
      final patched = utils.patchYamlConfig(utf8.decode(bytes));
      expect(patched, source);
      expect(utils.patchValidateConfig(patched), source);
    }
  });

  test('组模板、成员列表别名和本地覆盖互不影响', () {
    final groups = (loadSubscriptionYaml(subscription) as Map)['proxy-groups'] as List;
    expect(groups[0]['proxies'], ['香港', '日本', '美国']);
    expect(groups[1], {
      'name': '流媒体',
      'type': 'select',
      'proxies': ['节点选择', '香港', '日本', 'DIRECT'],
    });
    expect(groups[2], {
      'name': 'AI',
      'type': 'select',
      'proxies': ['美国'],
    });
    expect(groups[3]['url'], 'https://example.org/generate_204');
    expect(groups[3]['proxies'], groups[0]['proxies']);
  });

  test('两种 provider 继承模板，健康检查引用标量别名', () {
    final config = loadSubscriptionYaml(subscription) as Map;
    expect(config['proxy-providers']['a'], {
      'type': 'http',
      'interval': 86400,
      'health-check': {'enable': true, 'url': 'https://example.org/generate_204', 'interval': 300},
      'url': 'https://example.org/nodes.yaml',
      'path': './nodes.yaml',
    });
    expect(config['rule-providers']['media'], {
      'type': 'http',
      'behavior': 'domain',
      'interval': 86400,
      'url': 'https://example.org/media.yaml',
      'path': './media.yaml',
    });
  });

  test('合并序列左边优先，右边能补缺，显式字段写在合并键之前或之后都优先', () {
    final source = _fixture('node_merges');
    final proxies = (loadSubscriptionYaml(source) as Map)['proxies'] as List;
    expect(proxies[2]['password'], 'first');
    expect(proxies[2]['sni'], 'b.example.org');
    expect(proxies[3]['password'], 'second');
    expect(nodeIdentitiesOfYaml(source), {
      '甲': 'trojan|a.example.org|443',
      '乙': 'trojan|b.example.org|80',
      '丙': 'trojan|a.example.org|8443',
      '丁': 'trojan|b.example.org|8080',
    });
  });

  test('先展开多层继承，再合并节点；ws-opts 中的别名仍指向同一个只读映射', () {
    final proxies = (loadSubscriptionYaml(subscription) as Map)['proxies'] as List;
    expect(proxies[0]['tls'], isTrue);
    expect(proxies[0]['ws-opts'], {
      'path': '/proxy',
      'headers': {'Host': 'cdn.example.org'},
    });
    expect(proxies[1]['ws-opts'], same(proxies[0]['ws-opts']));
    expect(nodeIdentitiesOfYaml(subscription), {
      '香港': 'vless|hk.example.org|443',
      '日本': 'vless|jp.example.org|443',
      '美国': 'vless|us.example.org|8443',
    });
  });

  test('dns 内定义锚点、rules 引用整段列表；已展开配置经 JSON 和运行 YAML 编码不丢字段', () async {
    final config = loadSubscriptionYaml(subscription) as Map;
    expect(config['dns'], {
      'enable': true,
      'enhanced-mode': 'fake-ip',
      'nameserver': ['1.1.1.1', '8.8.8.8'],
      'proxy-server-nameserver': ['1.1.1.1', '8.8.8.8'],
    });
    expect(config['rules'], ['RULE-SET,media,流媒体', 'MATCH,节点选择']);
    // 模拟 getConfig 返回的普通 JSON 映射，不调用原生内核。
    final raw = jsonDecode(jsonEncode(config));
    final encoded = await encodeCompactYamlTask(raw);
    expect(encoded, isNot(contains('<<')));
    expect(loadYaml(encoded), raw);
  });

  test('proxies 引用整个列表、根映射合并出 proxies、首节点继承名字', () {
    final aliases = _fixture('list_alias');
    expect(nodeIdentitiesOfYaml(aliases), {'新加坡': 'http|sg.example.org|8080'});
    final merged = _fixture('root_merge');
    expect((loadSubscriptionYaml(merged) as Map)['proxies'][0]['name'], '台湾');
    expect(nodeIdentitiesOfYaml(merged), {'台湾': 'socks5|tw.example.org|1080'});
  });

  test('规则排在节点之前时保留跨段标量别名，也支持无缩进的节点列表', () {
    const source = '''
server: &host relay.example.org
rules: # 规则在前
- MATCH,DIRECT
proxies:
# 机场节点
- {name: 中转, type: http, port: 8080, server: *host}
''';
    expect(nodeIdentitiesOfYaml(source), {'中转': 'http|relay.example.org|8080'});
  });

  test('顶格写的流式节点列表不被截断，合并序列先展开每个来源的继承', () {
    const source = '''
base: &base {type: http, server: a.example.org, port: 80}
a: &a {<<: *base, name: 甲}
b: &b {type: socks5, port: 1080}
proxies: [
{<<: [*a, *b]}
]
rules:
  - MATCH,DIRECT
''';
    expect(nodeIdentitiesOfYaml(source), {'甲': 'http|a.example.org|80'});
  });

  test('只做浅合并，显式 null 也能覆盖，字符串键 << 保持原样', () {
    const source = '''
base: &base {tls: true, ws-opts: {path: /old, headers: {Host: a}}}
node: {tls: null, <<: *base, ws-opts: {path: /new}}
literal: {"<<": text}
tagged: {!!str <<: text}
''';
    final config = loadSubscriptionYaml(source) as Map;
    expect(config['node'], {
      'tls': null,
      'ws-opts': {'path': '/new'},
    });
    expect(config['literal'], {'<<': 'text'});
    expect(config['tagged'], {'<<': 'text'});
  });

  test('未定义别名、循环别名和非法合并来源不能生成错误的节点标识', () {
    for (final value in ['*missing', '&self {<<: *self}', '{<<: 1}', '{<<: [{type: http}, null]}']) {
      final source = 'proxies: [$value]';
      expect(() => loadSubscriptionYaml(source), throwsA(isA<YamlException>()));
      expect(nodeIdentitiesOfYaml(source), isEmpty);
    }
  });
}
