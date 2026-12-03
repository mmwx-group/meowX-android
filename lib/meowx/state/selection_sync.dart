import 'package:flutter/foundation.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/models/models.dart';

/// 一份订阅的组选择记忆：组名 → 选中的成员，以及选中的成员是节点时它的标识（组名 → 标识，见 node_identity.dart）。
///
/// 记在各自的 [Profile] 上（`selectedMap` / `selectedIdentities`），几份订阅里同名的组各记各的。
/// 主控把流量 / 到期写进节点名、名字天天变，只按名字记的话订阅一刷新就认不回来，select 组与固定了成员的
/// url-test / fallback 组跳回第一个成员；所以记选择时连同节点标识一起记，读的时候按 [resolveSelections] 认回。
/// 与 MeowX（Swift）的 `AppGroup.recordSelection` / `resolvedSelection` 同一套规则。
@immutable
class SelectionMemory {
  const SelectionMemory(this.selected, this.identities);

  final SelectedMap selected;
  final Map<String, String> identities;

  @override
  bool operator ==(Object other) =>
      other is SelectionMemory && mapEquals(other.selected, selected) && mapEquals(other.identities, identities);

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(selected.entries.map((e) => (e.key, e.value))),
    Object.hashAllUnordered(identities.entries.map((e) => (e.key, e.value))),
  );

  @override
  String toString() => 'SelectionMemory($selected, $identities)';
}

extension ProfileSelectionMemory on Profile {
  SelectionMemory get selectionMemory => SelectionMemory(selectedMap, selectedIdentities);

  Profile withSelectionMemory(SelectionMemory memory) =>
      copyWith(selectedMap: memory.selected, selectedIdentities: memory.identities);
}

/// 记下 [group] 选了 [member]：[member] 是节点（在 [nodeIdentities] 里）时连同它的标识一起记；是组、内置出站、
/// 或空串（url-test / fallback 取消固定）时清掉旧的标识。没有变化时原样返回 [memory]。
SelectionMemory recordSelection(
  SelectionMemory memory,
  String group,
  String member,
  Map<String, String> nodeIdentities,
) {
  final identity = member.isEmpty ? null : nodeIdentities[member];
  if (memory.selected[group] == member && memory.identities[group] == identity) return memory;
  final identities = Map<String, String>.of(memory.identities);
  if (identity == null) {
    identities.remove(group);
  } else {
    identities[group] = identity;
  }
  return SelectionMemory({...memory.selected, group: member}, identities);
}

/// 按当前配置的节点标识（[nodeIdentities]：节点名 → 标识）把记住的选择认一遍，返回改过的记忆；没有变化返回 null。
///
/// 逐个组：
/// - 记住的名字还是一个节点：就是它（名字优先）；顺手把它的标识补记上（升级前记的选择没有标识）。
/// - 名字不在了、记下的标识对得上现在的某个节点：那个节点改了名，换成它的新名字。
/// - 其余（成员是组 / 内置出站、没记过标识、节点真下架了）：原样留着。不把第一个成员写成用户的选择——
///   内核这时落到第一个成员上（见 [syncSelectionsFromCore]），节点回来了（原名或者改了名）还认原来选的。
/// [nodeIdentities] 为空（配置没解析出节点）时什么都不改。
SelectionMemory? resolveSelections(SelectionMemory memory, Map<String, String> nodeIdentities) {
  if (nodeIdentities.isEmpty) return null;
  Map<String, String>? byIdentity;
  SelectedMap? selected;
  Map<String, String>? identities;
  memory.selected.forEach((group, member) {
    if (member.isEmpty) return;
    final saved = memory.identities[group];
    final current = nodeIdentities[member];
    if (current != null) {
      if (current != saved) (identities ??= Map.of(memory.identities))[group] = current;
      return;
    }
    if (saved == null) return;
    final renamed = (byIdentity ??= {for (final entry in nodeIdentities.entries) entry.value: entry.key})[saved];
    if (renamed != null) (selected ??= Map.of(memory.selected))[group] = renamed;
  });
  if (selected == null && identities == null) return null;
  return SelectionMemory(selected ?? memory.selected, identities ?? memory.identities);
}

/// 订阅文件换了内容（刷新、手动编辑）时把这份订阅的选择记忆认一遍：先按旧内容 [previous] 补记标识
/// （升级后还没应用过配置、只有名字的旧记忆），再按新内容 [updated] 认回改了名的节点。没有变化返回 null。
/// 两份都是 节点名 → 标识（`nodeIdentitiesOfYaml`）。
///
/// 以前这里是比对新旧两份 proxies 猜「旧名 → 新名」的另一套规则（renamedNodes / remapSelections），现在统一按标识认，
/// 这一步只是它的特例；当前订阅应用配置时还会按交给内核的那份配置再认一次（`GlobalState._selectedMapForCore`）。
SelectionMemory? resolveSelectionsAfterUpdate(
  SelectionMemory memory, {
  required Map<String, String> previous,
  required Map<String, String> updated,
}) {
  final backfilled = resolveSelections(memory, previous) ?? memory;
  final resolved = resolveSelections(backfilled, updated) ?? backfilled;
  return resolved == memory ? null : resolved;
}

/// 内核报告的手选组当前成员与保存的选择对账：返回要保存的新记忆，没有变化返回 null。
///
/// 手选组的「当前成员」变了，有两种来历：
/// - 用户换了选择（或别处替他换了）：写回保存的选择（连同节点标识，见 [recordSelection]）。
/// - 保存的那个节点这会儿不在这个组里了（下架了、改名后认不回来），内核只能落到第一个成员上：
///   不写回。以前这里一律写回，原来的选择就被第一个成员永久盖掉，节点回来后也选不回去——
///   订阅每更新一次、节点名变一次，各组就都落回默认的那个节点。
SelectionMemory? syncSelectionsFromCore({
  required List<Group> previous,
  required List<Group> current,
  required SelectionMemory saved,
  required Map<String, String> nodeIdentities,
}) {
  var next = saved;
  for (final group in current) {
    if (group.type != GroupType.Selector) continue;
    final before = previous.getGroup(group.name);
    if (before == null || before.now == group.now) continue;
    final remembered = saved.selected[group.name];
    if (remembered == group.realNow) continue;
    final rememberedGone =
        remembered != null && remembered.isNotEmpty && !group.all.any((proxy) => proxy.name == remembered);
    if (rememberedGone) continue;
    next = recordSelection(next, group.name, group.realNow, nodeIdentities);
  }
  return identical(next, saved) ? null : next;
}
