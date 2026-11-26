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
