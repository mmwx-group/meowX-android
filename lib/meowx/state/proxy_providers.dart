import 'dart:convert';

import 'package:meowx/clash/clash.dart';
import 'package:meowx/providers/providers.dart';
import 'package:meowx/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 订阅里远程的 proxy-provider（http 节点集）；没有就是空。节点视图菜单据此决定给不给「更新节点集」（同 iOS）。
final remoteProvidersProvider = Provider.family<List<String>, String>((ref, type) {
  final all = ref.watch(providersProvider);
  return [
    for (final p in all)
      if (p.type == type && p.vehicleType.toUpperCase() == 'HTTP') p.name,
  ];
});

/// 正在更新节点集。
final updatingProvidersProvider = StateProvider.family<bool, String>((ref, type) => false);

/// 重新拉取全部远程节点集；返回失败的那几条（「名字: 原因」），全部成功是空。
Future<List<String>> updateRemoteProviders(WidgetRef ref, String type) async {
  final busy = ref.read(updatingProvidersProvider(type).notifier);
  if (busy.state) return const [];
  final names = ref.read(remoteProvidersProvider(type));
  if (names.isEmpty) return const [];
  busy.state = true;
  final failed = <String>[];
  try {
    final notifier = ref.read(providersProvider.notifier);
    await Future.wait(names.map((name) async {
      final id = jsonEncode({'type': type, 'name': name});
      final message = await clashCore.updateExternalProvider(providerName: id);
      if (message.isNotEmpty) failed.add('$name: $message');
      notifier.setProvider(await clashCore.getExternalProvider(id));
    }));
    if (type == 'Proxy') {
      if (ref.read(currentProfileProvider)?.dialerOverrides.isNotEmpty == true) globalState.appController.applyProfileDebounce(silence:true);
      globalState.appController.updateGroupsDebounce();
    }
  } finally {
    busy.state = false;
  }
  return failed;
}
