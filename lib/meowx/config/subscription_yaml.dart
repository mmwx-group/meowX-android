import 'dart:collection';

import 'package:yaml/yaml.dart';

/// Dart 直接读订阅时使用（刷新选择记忆、恢复旧备份）。运行配置由内核解析。
/// yaml 包已将别名指向原节点，但会把合并键留在映射里。
Object? loadSubscriptionYaml(String source) {
  final root = loadYamlNode(source);
  if (!source.contains('<<')) return root.value;

  // 同一锚点只展开一次。返回只读集合，多个别名可以安全地共用它。
  final resolved = Map<YamlNode, Object>.identity();
  Object? expand(YamlNode node) {
    if (node is YamlScalar) return node.value;
    return resolved.putIfAbsent(node, () {
      if (node is YamlList) {
        // 规则、组成员等纯标量列表无需复制。
        if (node.nodes.every((item) => item is YamlScalar)) return node;
        return List.unmodifiable(node.nodes.map(expand));
      }
      final result = <dynamic, dynamic>{};
      for (final entry in (node as YamlMap).nodes.entries) {
        final key = entry.key as YamlNode;
        final value = expand(entry.value);
        // 包里显式标了 !!str 的键也可能是 PLAIN，只有无标签、无引号的 << 才做合并。
        if (key is YamlScalar && key.value == '<<' && key.style == ScalarStyle.PLAIN && !key.span.text.contains('!')) {
          // YAML 1.1 浅合并：靠前的来源优先。显式键无论写在 << 前后都优先，包括 null。
          for (final map in value is List ? value : [value]) {
            if (map is! Map) throw YamlException('Expected a mapping in YAML merge.', entry.value.span);
            map.forEach((k, v) => result.putIfAbsent(k, () => v));
          }
        } else {
          result[key.value] = value;
        }
      }
      return UnmodifiableMapView(result);
    });
  }

  return expand(root);
}
