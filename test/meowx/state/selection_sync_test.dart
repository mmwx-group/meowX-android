import 'dart:convert';

import 'package:meowx/enum/enum.dart';
import 'package:meowx/meowx/state/node_identity.dart';
import 'package:meowx/meowx/state/selection_sync.dart';
import 'package:meowx/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

Group _group(String name, String now, List<String> members, {GroupType type = GroupType.Selector}) => Group(
  type: type,
  name: name,
  now: now,
  all: [for (final m in members) Proxy(name: m, type: 'Socks5')],
);

SelectionMemory _memory(Map<String, String> selected, [Map<String, String> identities = const {}]) =>
    SelectionMemory(selected, identities);

/// 订阅刷新前后按标识认一遍后的选择（只看名字）；没有变化时原样
Map<String, String> _afterUpdate(Map<String, String> selected, String before, String after) {
  final memory = _memory(selected);
  final resolved = resolveSelectionsAfterUpdate(
    memory,
    previous: nodeIdentitiesOfYaml(before),
    updated: nodeIdentitiesOfYaml(after),
  );
  return (resolved ?? memory).selected;
}

void main() {
  const ids = {'香港': 'ss|hk.example|443', '东京': 'ss|jp.example|443'};

  test('用户换了选择：内核的当前成员写回保存的选择，连同节点标识', () {
    final next = syncSelectionsFromCore(
      previous: [_group('代理', '香港', ['香港', '东京'])],
      current: [_group('代理', '东京', ['香港', '东京'])],
      saved: _memory({'代理': '香港', '别的组': 'x'}, {'代理': 'ss|hk.example|443'}),
      nodeIdentities: ids,
    );
    expect(next, _memory({'代理': '东京', '别的组': 'x'}, {'代理': 'ss|jp.example|443'}));
  });

  test('保存的节点不在新列表里（下架 / 改名后认不回来、新增节点排在最前）：不被第一个成员盖掉', () {
    final next = syncSelectionsFromCore(
      previous: [_group('代理', '香港 剩 80G', ['香港 剩 80G', '东京'])],
      current: [_group('代理', '新节点', ['新节点', '香港 剩 79G', '东京'])],
      saved: _memory({'代理': '香港 剩 80G'}),
      nodeIdentities: ids,
    );
    expect(next, isNull);
  });

  test('保存的节点还在、内核却换了：照旧写回；没有保存过的组也写回；换成组时不记标识', () {
    expect(
      syncSelectionsFromCore(
        previous: [_group('代理', '香港', ['香港', '东京'])],
        current: [_group('代理', '东京', ['新节点', '香港', '东京'])],
        saved: _memory({'代理': '香港'}),
        nodeIdentities: ids,
      ),
      _memory({'代理': '东京'}, {'代理': 'ss|jp.example|443'}),
    );
    expect(
      syncSelectionsFromCore(
        previous: [_group('代理', '香港', ['香港', '东京'])],
        current: [_group('代理', '东京', ['香港', '东京'])],
        saved: _memory({}),
        nodeIdentities: ids,
      ),
      _memory({'代理': '东京'}, {'代理': 'ss|jp.example|443'}),
    );
    expect(
      syncSelectionsFromCore(
        previous: [_group('代理', '香港', ['香港', '自动'])],
        current: [_group('代理', '自动', ['香港', '自动'])],
        saved: _memory({'代理': '香港'}, {'代理': 'ss|hk.example|443'}),
        nodeIdentities: ids,
      ),
      _memory({'代理': '自动'}),
    );
  });

  test('界面显示：保存的节点不在组里时显示内核实际在用的成员，回来后又显示它', () {
    final gone = _group('代理', '新节点', ['新节点', '东京']);
    expect(gone.remembers('香港'), isFalse);
    expect(gone.currentSelected('香港'), '新节点');
    final back = _group('代理', '香港', ['新节点', '香港', '东京']);
    expect(back.currentSelected('香港'), '香港');
    // 刚点完、内核还没回报时仍先显示用户点的那个
    expect(_group('代理', '新节点', ['新节点', '香港']).currentSelected('香港'), '香港');
    expect(gone.currentSelected(null), '新节点');
  });

  test('当前成员没变、自动组、新出现的组：都不动保存的选择', () {
    expect(
      syncSelectionsFromCore(
        previous: [
          _group('代理', '香港', ['香港', '东京']),
          _group('自动', '香港', ['香港', '东京'], type: GroupType.URLTest),
        ],
        current: [
          _group('代理', '香港', ['香港', '东京']),
          _group('自动', '东京', ['香港', '东京'], type: GroupType.URLTest),
          _group('新组', '东京', ['香港', '东京']),
        ],
        saved: _memory({'代理': '香港'}),
        nodeIdentities: ids,
      ),
      isNull,
    );
  });

  test('记选择：节点连同标识记下；改选成组 / 取消固定时清掉标识；没变时原样返回', () {
    var memory = recordSelection(_memory({}), '代理', '香港', ids);
    expect(memory, _memory({'代理': '香港'}, {'代理': 'ss|hk.example|443'}));
    expect(identical(recordSelection(memory, '代理', '香港', ids), memory), isTrue);
    memory = recordSelection(memory, '代理', '自动选择', ids);
    expect(memory, _memory({'代理': '自动选择'}));
    memory = recordSelection(recordSelection(memory, '自动', '东京', ids), '自动', '', ids);
    expect(memory, _memory({'代理': '自动选择', '自动': ''}));
    // 还没记过标识的同一个名字：补记
    expect(
      recordSelection(_memory({'代理': '香港'}), '代理', '香港', ids),
      _memory({'代理': '香港'}, {'代理': 'ss|hk.example|443'}),
    );
  });

  // 与 MeowX（Swift）SelectionScopeTests.renamedNode 同一组用例
  group('按标识认回', () {
    const before = {'香港 剩余 80G': 'ss|hk.example|443', '日本 剩余 80G': 'ss|jp.example|443'};
    const after = {'新加坡': 'ss|sg.example|443', '香港 剩余 79G': 'ss|hk.example|443', '日本 剩余 79G': 'ss|jp.example|443'};

    test('节点改名：按记下的标识认回新名字并改写记忆', () {
      final memory = recordSelection(_memory({}), '节点选择', '日本 剩余 80G', before);
      expect(resolveSelections(memory, before), isNull);
      final resolved = resolveSelections(memory, after)!;
      expect(resolved.selected['节点选择'], '日本 剩余 79G'); // 不落到新增的「新加坡」上
      expect(resolved.identities['节点选择'], 'ss|jp.example|443');
      expect(resolveSelections(resolved, after), isNull);
    });

    test('名字优先：名字还在就用它（哪怕标识变了），并改记新标识', () {
      final memory = _memory({'节点选择': '日本 剩余 79G'}, {'节点选择': 'ss|hk.example|443'});
      expect(resolveSelections(memory, after), _memory({'节点选择': '日本 剩余 79G'}, {'节点选择': 'ss|jp.example|443'}));
    });

    test('旧记忆只有名字：名字还在时补记标识，下一次改名就认得回来', () {
      final legacy = _memory({'旧记忆': '香港 剩余 79G'});
      final backfilled = resolveSelections(legacy, after)!;
      expect(backfilled, _memory({'旧记忆': '香港 剩余 79G'}, {'旧记忆': 'ss|hk.example|443'}));
      expect(resolveSelections(backfilled, {'香港 剩余 78G': 'ss|hk.example|443'})!.selected, {'旧记忆': '香港 剩余 78G'});
    });

    test('没记过标识又改了名、节点下架了、成员是组：原样留着，不写成第一个成员；节点回来后认回', () {
      expect(resolveSelections(_memory({'没救的': '早就没了'}), after), isNull);
      final gone = _memory({'下架': '美国'}, {'下架': 'ss|us.example|443'});
      expect(resolveSelections(gone, after), isNull);
      // 内核落到第一个成员上也不写回
      expect(
        syncSelectionsFromCore(
          previous: [_group('下架', '美国', ['美国', '新加坡'])],
          current: [_group('下架', '新加坡', ['新加坡', '香港 剩余 79G'])],
          saved: gone,
          nodeIdentities: after,
        ),
        isNull,
      );
      // 节点换了个名字回来了
      expect(resolveSelections(gone, {...after, '美国 剩余 10G': 'ss|us.example|443'})!.selected, {'下架': '美国 剩余 10G'});
      expect(resolveSelections(_memory({'节点选择': '自动选择'}), after), isNull);
      expect(resolveSelections(_memory({'自动': ''}, {'自动': 'ss|hk.example|443'}), after), isNull);
      // 配置没解析出节点：什么都不改
      expect(resolveSelections(gone, const {}), isNull);
    });

    test('两份订阅里同名的组各记各的，互不影响', () {
      var a = Profile(id: 'a', autoUpdateDuration: const Duration(days: 1));
      final b0 = Profile(id: 'b', autoUpdateDuration: const Duration(days: 1));
      a = a.withSelectionMemory(recordSelection(a.selectionMemory, '节点选择', '香港 剩余 80G', before));
      final b = b0.withSelectionMemory(recordSelection(b0.selectionMemory, '节点选择', '日本 剩余 80G', before));
      a = a.withSelectionMemory(resolveSelections(a.selectionMemory, after)!);
      expect(a.selectedMap, {'节点选择': '香港 剩余 79G'});
      expect(b.selectedMap, {'节点选择': '日本 剩余 80G'});
      expect(b.selectedIdentities, {'节点选择': 'ss|jp.example|443'});
    });

    test('订阅里存着的记忆：旧数据没有标识也读得出；标识随订阅一起存取', () {
      final legacy = Profile.fromJson({
        'id': '1',
        'autoUpdateDuration': 86400000000,
        'selectedMap': {'节点选择': '香港'},
      });
      expect(legacy.selectedMap, {'节点选择': '香港'});
      expect(legacy.selectedIdentities, isEmpty);
      final withIds = legacy.withSelectionMemory(resolveSelections(legacy.selectionMemory, ids)!);
      final back = Profile.fromJson(jsonDecode(jsonEncode(withIds.toJson())) as Map<String, Object?>);
      expect(back.selectedIdentities, {'节点选择': 'ss|hk.example|443'});
      expect(back.selectionMemory, withIds.selectionMemory);
    });
  });

  // 订阅文件换了内容时（Profile.saveFile）：先按旧内容补记标识，再按新内容认。以前那套比对新旧 proxies 的用例在新机制下的结果
  group('订阅更新后认回改了名的节点', () {
    test('模板里的地址和凭据也参与识别，同入口节点改名后仍选中原来的那个', () {
      const before = '''
base: &base {type: trojan, server: hk.example, port: 443}
first: &first {<<: *base, password: first}
second: &second {<<: *base, password: second}
proxies:
  - {name: 香港1, <<: *first}
  - {name: 香港2, <<: *second}
''';
      final after = before.replaceAll('香港', '新香港');
      expect(_afterUpdate({'代理': '香港2'}, before, after), {'代理': '新香港2'});
    });

    const before = '''
mixed-port: 7890
proxies:
  - {name: "香港 398.22GB📊 26Days⏳", type: trojan, server: hk.example.com, port: 443, password: p}
  - name: 东京
    type: ss
    server: jp.example.com
    port: 8388
    cipher: aes-128-gcm
    password: p
  - {name: 同机房 A, type: vless, server: dup.example.com, port: 443, uuid: a}
  - {name: 同机房 B, type: vless, server: dup.example.com, port: 443, uuid: b}
  - {name: 要下线的, type: ss, server: gone.example.com, port: 1, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: 代理, type: select, proxies: [东京]}
rules:
  - MATCH,代理
''';
    const after = '''
proxies:
- {name: 新节点, type: trojan, server: new.example.com, port: 443, password: p}
- {name: "香港 397.10GB📊 25Days⏳", type: trojan, server: hk.example.com, port: 443, password: p}
- {name: 东京, type: ss, server: jp.example.com, port: 8388, cipher: aes-128-gcm, password: p}
- {name: 同机房 甲, type: vless, server: dup.example.com, port: 443, uuid: a}
- {name: 同机房 乙, type: vless, server: dup.example.com, port: 443, uuid: b}
proxy-groups:
- {name: 代理, type: select, proxies: [新节点]}
rules: [MATCH,代理]
''';

    test('只有名字的旧记忆：改了名的认回；同一入口的几个按凭据分得清；没变的、下线的、取消固定的不动', () {
      final memory = _memory({
        '代理': '香港 398.22GB📊 26Days⏳',
        '流媒体': '东京',
        'A': '同机房 A',
        'B': '同机房 B',
        '下线': '要下线的',
        '自动': '',
      });
      final resolved = resolveSelectionsAfterUpdate(
        memory,
        previous: nodeIdentitiesOfYaml(before),
        updated: nodeIdentitiesOfYaml(after),
      )!;
      expect(resolved.selected, {
        '代理': '香港 397.10GB📊 25Days⏳',
        '流媒体': '东京',
        'A': '同机房 甲',
        'B': '同机房 乙',
        '下线': '要下线的',
        '自动': '',
      });
      expect(resolved.identities['代理'], 'trojan|hk.example.com|443');
      expect(resolved.identities['下线'], 'ss|gone.example.com|1'); // 补记了，回来就认得
      expect(resolved.identities.containsKey('自动'), isFalse);
      // 认过之后再认一遍不变
      expect(
        resolveSelectionsAfterUpdate(resolved, previous: nodeIdentitiesOfYaml(after), updated: nodeIdentitiesOfYaml(after)),
        isNull,
      );
    });

    test('旧名在新订阅里还在（换给了别的节点）：名字优先；内容解析不了：不改名', () {
      const swapped = '''
proxies:
  - {name: 东京, type: trojan, server: hk.example.com, port: 443, password: p}
  - {name: "香港 398.22GB📊 26Days⏳", type: ss, server: jp.example.com, port: 8388, cipher: aes-128-gcm, password: p}
''';
      expect(_afterUpdate({'代理': '东京'}, before, swapped), {'代理': '东京'});
      expect(_afterUpdate({'代理': '香港 398.22GB📊 26Days⏳'}, before, swapped), {'代理': '香港 398.22GB📊 26Days⏳'});
      expect(_afterUpdate({'代理': '香港 398.22GB📊 26Days⏳'}, before, 'not: [yaml'), {'代理': '香港 398.22GB📊 26Days⏳'});
      expect(_afterUpdate({'代理': '香港 398.22GB📊 26Days⏳'}, 'rules: []', after), {'代理': '香港 398.22GB📊 26Days⏳'});
    });

    test('主控真实格式：几个节点共用一个入口、凭据不同时认得回；同一个 443 只靠 SNI 分流、凭据也一样时不认、保持原样', () {
      const old = '''
proxies:
  - {name: "香港 01 75.9GB📊 12天⏳", type: vless, server: hk.example.com, port: 443, uuid: u, servername: a.example.com}
  - {name: "香港 02 75.9GB📊 12天⏳", type: vless, server: hk.example.com, port: 443, uuid: u, servername: b.example.com}
  - {name: "日本 72.5%📊 20261028⏳", type: trojan, server: jp.example.com, port: 443, password: p}
  - {name: "美国 398.22GB📊 26Days⏳", type: ss, server: us.example.com, port: 8388, cipher: aes-128-gcm, password: p}
  - {name: "台湾 01 75.9GB📊 12天⏳", type: vless, server: tw.example.com, port: 443, uuid: t1}
  - {name: "台湾 02 75.9GB📊 12天⏳", type: vless, server: tw.example.com, port: 443, uuid: t2}
''';
      const updated = '''
proxies:
  - {name: 新节点, type: ss, server: new.example.com, port: 1, cipher: aes-128-gcm, password: p}
  - {name: "香港 01 75.8GB📊 11天⏳", type: vless, server: hk.example.com, port: 443, uuid: u, servername: a.example.com}
  - {name: "香港 02 75.8GB📊 11天⏳", type: vless, server: hk.example.com, port: 443, uuid: u, servername: b.example.com}
  - {name: "日本 71.0%📊 20261028⏳", type: trojan, server: jp.example.com, port: 443, password: p, udp: true}
  - {name: "美国 397.10GB📊 25Days⏳", type: ss, server: us.example.com, port: 8388, cipher: aes-128-gcm, password: p}
  - {name: "台湾 02 75.8GB📊 11天⏳", type: vless, server: tw.example.com, port: 443, uuid: t2}
  - {name: "台湾 01 75.8GB📊 11天⏳", type: vless, server: tw.example.com, port: 443, uuid: t1}
''';
      expect(
        _afterUpdate({
          '1': '香港 01 75.9GB📊 12天⏳',
          '2': '香港 02 75.9GB📊 12天⏳',
          '3': '日本 72.5%📊 20261028⏳', // 节点多了字段也认得（标识只看类型 / 服务器 / 端口 / 凭据）
          '4': '美国 398.22GB📊 26Days⏳',
          '5': '台湾 01 75.9GB📊 12天⏳', // 换了顺序也认得
          '6': '台湾 02 75.9GB📊 12天⏳',
        }, old, updated),
        {
          '1': '香港 01 75.9GB📊 12天⏳',
          '2': '香港 02 75.9GB📊 12天⏳',
          '3': '日本 71.0%📊 20261028⏳',
          '4': '美国 397.10GB📊 25Days⏳',
          '5': '台湾 01 75.8GB📊 11天⏳',
          '6': '台湾 02 75.8GB📊 11天⏳',
        },
      );
    });

    test('增删节点错位：不按位置误迁', () {
      const old = '''
proxies:
  - {name: "香港 01 75.9GB📊", type: vless, server: hk.example.com, port: 443, uuid: a}
  - {name: "香港 02 75.9GB📊", type: vless, server: hk.example.com, port: 443, uuid: b}
''';
      // 去掉了 01、末尾加了 03：节点数没变，按位置对应的话 01 会被迁到 02 上
      const shifted = '''
proxies:
  - {name: "香港 02 75.8GB📊", type: vless, server: hk.example.com, port: 443, uuid: b}
  - {name: "香港 03 75.8GB📊", type: vless, server: hk.example.com, port: 443, uuid: c}
''';
      expect(
        _afterUpdate({'1': '香港 01 75.9GB📊', '2': '香港 02 75.9GB📊'}, old, shifted),
        {'1': '香港 01 75.9GB📊', '2': '香港 02 75.8GB📊'},
      );
    });

    test('dialer-proxy 的入口改了名照样认；同一落地、凭据也一样的几个不认', () {
      const old = '''
proxies:
  - {name: "入口 75.9GB📊", type: ss, server: entry.example.com, port: 1, cipher: aes-128-gcm, password: p}
  - {name: "落地 75.9GB📊 12天⏳", type: trojan, server: land.example.com, port: 443, password: p, dialer-proxy: "入口 75.9GB📊"}
  - {name: "落地 12.0GB📊 3天⏳", type: trojan, server: land.example.com, port: 443, password: p, dialer-proxy: 中转}
''';
      const updated = '''
proxies:
  - {name: "入口 75.8GB📊", type: ss, server: entry.example.com, port: 1, cipher: aes-128-gcm, password: p}
  - {name: "落地 75.8GB📊 11天⏳", type: trojan, server: land.example.com, port: 443, password: p, dialer-proxy: "入口 75.8GB📊"}
  - {name: "落地 11.9GB📊 2天⏳", type: trojan, server: land.example.com, port: 443, password: p, dialer-proxy: 中转}
  - {name: 新节点, type: ss, server: new.example.com, port: 1, cipher: aes-128-gcm, password: p}
''';
      expect(
        _afterUpdate({'入口': '入口 75.9GB📊', '落地': '落地 75.9GB📊 12天⏳'}, old, updated),
        {'入口': '入口 75.8GB📊', '落地': '落地 75.9GB📊 12天⏳'},
      );
    });

    test('同一入口按凭据认：凭据对得上的才是它，名字像也不算', () {
      const old = '''
proxies:
  - {name: "日本 75.9GB📊", type: ss, server: jp.example.com, port: 1, cipher: aes-128-gcm, password: a}
  - {name: "香港 75.9GB📊", type: ss, server: jp.example.com, port: 1, cipher: aes-128-gcm, password: b}
''';
      const updated = '''
proxies:
  - {name: "香港 75.8GB📊", type: ss, server: jp.example.com, port: 1, cipher: aes-128-gcm, password: a}
  - {name: 其它, type: ss, server: jp.example.com, port: 1, cipher: aes-128-gcm, password: c}
''';
      expect(
        _afterUpdate({'1': '日本 75.9GB📊', '2': '香港 75.9GB📊'}, old, updated),
        {'1': '香港 75.8GB📊', '2': '香港 75.9GB📊'},
      );
    });
  });
}
