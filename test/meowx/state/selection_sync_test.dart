import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/meowx/state/selection_sync.dart';
import 'package:bett_box/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

Group _group(String name, String now, List<String> members, {GroupType type = GroupType.Selector}) => Group(
  type: type,
  name: name,
  now: now,
  all: [for (final m in members) Proxy(name: m, type: 'Socks5')],
);

void main() {
  test('用户换了选择：内核的当前成员写回保存的选择', () {
    final next = syncSelectionsFromCore(
      previous: [_group('代理', '香港', ['香港', '东京'])],
      current: [_group('代理', '东京', ['香港', '东京'])],
      saved: {'代理': '香港', '别的组': 'x'},
    );
    expect(next, {'代理': '东京', '别的组': 'x'});
  });

  test('保存的节点不在新列表里（订阅更新后改名 / 新增节点排在最前）：不被第一个成员盖掉', () {
    // 订阅更新：原来选的「香港 剩 80G」改名成「香港 剩 79G」，最前面还多了一个新节点
    final next = syncSelectionsFromCore(
      previous: [_group('代理', '香港 剩 80G', ['香港 剩 80G', '东京'])],
      current: [_group('代理', '新节点', ['新节点', '香港 剩 79G', '东京'])],
      saved: {'代理': '香港 剩 80G'},
    );
    expect(next, isNull);
  });

  test('保存的节点还在、内核却换了：照旧写回；没有保存过的组也写回', () {
    expect(
      syncSelectionsFromCore(
        previous: [_group('代理', '香港', ['香港', '东京'])],
        current: [_group('代理', '东京', ['新节点', '香港', '东京'])],
        saved: {'代理': '香港'},
      ),
      {'代理': '东京'},
    );
    expect(
      syncSelectionsFromCore(
        previous: [_group('代理', '香港', ['香港', '东京'])],
        current: [_group('代理', '东京', ['香港', '东京'])],
        saved: {},
      ),
      {'代理': '东京'},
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

  group('节点改名后认回同一个节点', () {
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

    test('同一（类型, 服务器, 端口）只是名字变了：旧名对到新名；分不清的、没变的、下线的不动', () {
      expect(renamedNodes(before, after), {'香港 398.22GB📊 26Days⏳': '香港 397.10GB📊 25Days⏳'});
    });

    test('保存的选择跟着换名；没有改名时返回 null', () {
      final renames = renamedNodes(before, after);
      expect(
        remapSelections({'代理': '香港 398.22GB📊 26Days⏳', '流媒体': '东京', '自动': ''}, renames),
        {'代理': '香港 397.10GB📊 25Days⏳', '流媒体': '东京', '自动': ''},
      );
      expect(remapSelections({'代理': '东京'}, renames), isNull);
      expect(remapSelections({'代理': '东京'}, const {}), isNull);
    });

    test('旧名在新订阅里还在（换给了别的节点）、内容解析不了：不改', () {
      const swapped = '''
proxies:
  - {name: 东京, type: trojan, server: hk.example.com, port: 443, password: p}
  - {name: "香港 398.22GB📊 26Days⏳", type: ss, server: jp.example.com, port: 8388, cipher: aes-128-gcm, password: p}
''';
      expect(renamedNodes(before, swapped), isEmpty);
      expect(renamedNodes(before, 'not: [yaml'), isEmpty);
      expect(renamedNodes('rules: []', after), isEmpty);
    });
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
        saved: {'代理': '香港'},
      ),
      isNull,
    );
  });
}
