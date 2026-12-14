import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:meowx/meowx/config/subscription_yaml.dart';

/// 节点名 → 标识：组的选择记忆靠它认回改了名的节点（见 selection_sync.dart 的 [resolveSelections]）。
///
/// 主控把流量 / 到期写进节点名（「香港 01 75.9GB📊 12天⏳」），名字天天变，按「类型|服务器|端口」认（端口范围原样写）。
/// 撞了的（几个节点共用一个入口：中转 / 套餐入口常见一个服务器端口下挂一串节点、只靠各自的 uuid / password / psk 区分）
/// 再带上凭据的摘要 `|k<8 位十六进制>`；标识会落盘，不放明文。凭据也一样（同一个 443 只靠 SNI 分流之类）才带名字
/// `|<节点名>`——这样的节点改名后认不回来。标识唯一的节点不带后缀。
///
/// 与 MeowX（Swift）的 `OutboundManager.nodeIdentities` 逐字一致（同一组夹具测过）。
/// [proxies] 是配置里的 `proxies:` 列表（clash 的 proxy 映射），没有名字的条目跳过。
Map<String, String> nodeIdentities(Iterable<Object?> proxies) {
  final nodes = <(String, Map<dynamic, dynamic>)>[];
  for (final proxy in proxies) {
    if (proxy is! Map) continue;
    final name = proxy['name']?.toString() ?? '';
    if (name.isNotEmpty) nodes.add((name, proxy));
  }
  final baseCounts = <String, int>{};
  for (final (_, proxy) in nodes) {
    final base = _baseKey(proxy);
    baseCounts[base] = (baseCounts[base] ?? 0) + 1;
  }
  // 撞了入口、写了凭据的：带凭据摘要（同名的取第一个，同 Swift 的 uniquingKeysWith）
  final withCredential = <String, String>{};
  for (final (name, proxy) in nodes) {
    final base = _baseKey(proxy);
    if ((baseCounts[base] ?? 0) <= 1) continue;
    final digest = _credentialDigest(proxy);
    if (digest != null) withCredential.putIfAbsent(name, () => '$base|k$digest');
  }
  final credentialCounts = <String, int>{};
  for (final key in withCredential.values) {
    credentialCounts[key] = (credentialCounts[key] ?? 0) + 1;
  }
  final identities = <String, String>{};
  for (final (name, proxy) in nodes) {
    final base = _baseKey(proxy);
    final withKey = withCredential[name];
    if ((baseCounts[base] ?? 0) <= 1) {
      identities[name] = base;
    } else if (withKey != null && credentialCounts[withKey] == 1) {
      identities[name] = withKey;
    } else {
      identities[name] = '$base|$name';
    }
  }
  return identities;
}

/// 一份订阅文件里各节点的标识；解析失败返回空表。
/// 文件可能有几 MB，调用方应放到后台 isolate 里跑。
Map<String, String> nodeIdentitiesOfYaml(String yaml) {
  Object? parsed;
  try {
    parsed = loadSubscriptionYaml(_proxiesSection(yaml));
  } catch (_) {
    return const {};
  }
  final list = parsed is Map ? parsed['proxies'] : null;
  return list is List ? nodeIdentities(list) : const {};
}

/// 当前订阅（交给内核的那份运行配置）里各节点的标识。应用配置时由 [captureNodeIdentities] 更新，不落盘。
final localNodeIdentities = ValueNotifier<Map<String, String>>(const {});

/// 从要交给内核的那份配置里记下各节点的标识。在 `patchRawConfig` 里调（同 `captureNodeKeys`）。
void captureNodeIdentities(Map<String, dynamic> rawConfig) {
  final proxies = rawConfig['proxies'];
  final next = proxies is List ? nodeIdentities(proxies) : const <String, String>{};
  if (!mapEquals(next, localNodeIdentities.value)) localNodeIdentities.value = next;
}

/// 类型|服务器|端口：类型、服务器转小写；写了 `port-range` 时原样用它，否则用 `port`（没写为 0）
String _baseKey(Map<dynamic, dynamic> proxy) {
  final type = (proxy['type']?.toString() ?? '').toLowerCase();
  final server = (proxy['server']?.toString() ?? '').toLowerCase();
  final range = proxy['port-range'];
  return '$type|$server|${range != null ? range.toString() : _port(proxy['port'])}';
}

String _port(Object? port) {
  if (port is int) return '$port';
  if (port is num) return '${port.toInt()}';
  return '${int.tryParse(port?.toString().trim() ?? '') ?? 0}';
}

/// 节点凭据（各协议区分用户的那几个字段）SHA-256 的前 4 字节（8 位十六进制）；一个都没写时为 null。
/// 字段与顺序同 Swift：uuid、password、psk、id、username、private-key、pre-shared-key（旧写法 preshared-key）、
/// auth-key，没写的当空串，用 U+001F 连起来。
String? _credentialDigest(Map<dynamic, dynamic> proxy) {
  String? field(String key) => proxy[key]?.toString();
  final fields = [
    field('uuid'),
    field('password'),
    field('psk'),
    field('id'),
    field('username'),
    field('private-key'),
    field('pre-shared-key') ?? field('preshared-key'),
    field('auth-key'),
  ];
  if (!fields.any((value) => value != null && value.isNotEmpty)) return null;
  final joined = fields.map((value) => value ?? '').join('\u001F');
  return sha256.convert(utf8.encode(joined)).bytes.take(4).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

// 只截取普通的块列表。流式列表的括号和元素也可以顶格，交给 YAML 解析器判断边界。
RegExp _blockList(String key) => RegExp('^$key' r'[ \t]*:(?:\s*#.*\r?\n)*\s*(?=-[ \t])', multiLine: true);

final _proxyBlock = _blockList('proxies');
final _ruleBlock = _blockList('rules');
final _nextSection = RegExp(r'^[^\s#\]}-]', multiLine: true);

int _sectionEnd(String yaml, int offset) => _nextSection.allMatches(yaml, offset).firstOrNull?.start ?? yaml.length;

/// 通常只解析顶层 proxies。别名可以引用前面任意段的锚点，根映射也可以合并出 proxies。
String _proxiesSection(String yaml) {
  final start = _proxyBlock.firstMatch(yaml);
  if (start != null) {
    final end = _sectionEnd(yaml, start.end);
    if (start.start == 0 || yaml.lastIndexOf('*', end - 1) < start.end || yaml.lastIndexOf('&', start.start) < 0) {
      return yaml.substring(start.start, end);
    }
    yaml = yaml.substring(0, end);
  } else if (!yaml.contains('proxies')) {
    return '';
  }

  // 规则也可能排在节点前面。没有定义锚点的规则段仍可整段跳过。
  final rules = _ruleBlock.firstMatch(yaml);
  if (rules != null) {
    final end = _sectionEnd(yaml, rules.end);
    if (yaml.lastIndexOf('&', end - 1) < rules.start) return yaml.replaceRange(rules.start, end, '');
  }
  return yaml;
}
