import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/models/models.dart';
import 'package:yaml/yaml.dart';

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

/// 订阅更新前后，哪些节点只是改了名字：旧名 → 新名。
///
/// 按「类型 + 服务器 + 端口」认同一个节点。主控把外部节点的剩余流量、剩余天数拼在节点名后面
/// （「香港 398.22GB📊 26Days⏳」），用量一变名字就变；选择是按名字记的，不认回来的话每次更新订阅都丢。
/// 同一个（类型, 服务器, 端口）在任一侧对应多个节点时不认（分不清谁是谁）；旧名在新订阅里仍然存在时也不改。
/// 解析失败返回空表。两份 YAML 可能有几 MB，调用方应放到后台 isolate 里跑。
Map<String, String> renamedNodes(String oldYaml, String newYaml) {
  Map<String, String?> byIdentity(String text) {
    final nodes = <String, String?>{};
    Object? parsed;
    try {
      parsed = loadYaml(_proxiesSection(text));
    } catch (_) {
      return nodes;
    }
    final list = parsed is Map ? parsed['proxies'] : null;
    if (list is! List) return nodes;
    for (final node in list) {
      if (node is! Map) continue;
      final name = node['name'], type = node['type'], server = node['server'], port = node['port'];
      if (name is! String || type == null || server == null || port == null) continue;
      final identity = '$type|$server|$port';
      // 同一身份出现第二次：记成 null，表示分不清
      nodes[identity] = nodes.containsKey(identity) ? null : name;
    }
    return nodes;
  }

  final before = byIdentity(oldYaml), after = byIdentity(newYaml);
  if (before.isEmpty || after.isEmpty) return const {};
  final stillThere = after.values.whereType<String>().toSet();
  final renames = <String, String>{};
  before.forEach((identity, oldName) {
    final newName = after[identity];
    if (oldName == null || newName == null || oldName == newName || stillThere.contains(oldName)) return;
    renames[oldName] = newName;
  });
  return renames;
}

/// 只取顶层的 `proxies:` 这一段来解析，不去解析整份配置（规则可能有几万行）。
String _proxiesSection(String yaml) {
  final start = RegExp(r'^proxies\s*:', multiLine: true).firstMatch(yaml);
  if (start == null) return '';
  // 下一个顶层键：行首不是空白、不是 `-`、不是注释
  final next = RegExp(r'^[^\s#-]', multiLine: true).firstMatch(yaml.substring(start.end));
  return next == null ? yaml.substring(start.start) : yaml.substring(start.start, start.end + next.start);
}

/// 把保存的选择里改了名的节点换成新名字；没有要换的返回 null
SelectedMap? remapSelections(SelectedMap saved, Map<String, String> renames) {
  if (renames.isEmpty) return null;
  SelectedMap? next;
  saved.forEach((group, node) {
    final renamed = renames[node];
    if (renamed != null) (next ??= SelectedMap.from(saved))[group] = renamed;
  });
  return next;
}
