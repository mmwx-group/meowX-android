import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/models/models.dart';

/// 内核报告的手选组当前成员与保存的选择对账：返回要保存的新映射，没有变化返回 null。
///
/// 手选组的「当前成员」变了，有两种来历：
/// - 用户换了选择（或别处替他换了）：写回保存的选择。
/// - 保存的那个节点这会儿不在这个组里了（订阅更新后改了名、被去掉），内核只能落到第一个成员上：
///   不写回。以前这里一律写回，原来的选择就被第一个成员永久盖掉，节点回来后也选不回去——
///   订阅每更新一次、节点名变一次，各组就都落回默认的那个节点。
SelectedMap? syncSelectionsFromCore({
  required List<Group> previous,
  required List<Group> current,
  required SelectedMap saved,
}) {
  SelectedMap? next;
  for (final group in current) {
    if (group.type != GroupType.Selector) continue;
    final before = previous.getGroup(group.name);
    if (before == null || before.now == group.now) continue;
    final remembered = saved[group.name];
    if (remembered == group.realNow) continue;
    final rememberedGone =
        remembered != null && remembered.isNotEmpty && !group.all.any((proxy) => proxy.name == remembered);
    if (rememberedGone) continue;
    (next ??= SelectedMap.from(saved))[group.name] = group.realNow;
  }
  return next;
}
