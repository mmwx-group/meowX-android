import 'dart:async';

import 'package:meowx/clash/clash.dart';
import 'package:meowx/common/common.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/proxies/entry_pick.dart';
import '../panel/realtime.dart';
import 'realtime_sync.dart';

/// 管理员自选入口的自动回退（规格 MeowX 仓库 Design/entry-pick.md §2 / §3）：内核清掉固定后推来 `meowEntryPinReleased`，
/// 这里记一行日志、刷新入口表（节点上的图钉换回分叉），App 在前台时弹「{名称} 不可用」提醒。不发系统通知（用户定的）。
/// 界面不在时（安卓上界面被收）事件没人收：固定照样在内核里清掉了，只是不提醒。
class EntryPinNotices {
  EntryPinNotices(
    this.ref, {
    Stream<Map<String, Object?>>? messages,
    void Function(EntryPinRelease release)? show,
    bool Function()? foreground,
    void Function(String line)? log,
  }) : _messages = messages ?? clashMessage.controller.stream,
       _show = show ?? showEntryPinReleased,
       _foreground = foreground ?? _resumed,
       _log = log ?? commonPrint.log;

  final Ref ref;
  final Stream<Map<String, Object?>> _messages;
  final void Function(EntryPinRelease release) _show;
  final bool Function() _foreground;
  final void Function(String line) _log;
  StreamSubscription<Map<String, Object?>>? _sub;

  static bool _resumed() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void start() {
    _sub = _messages.where((m) => m['type'] == 'meowEntryPinReleased').listen((m) => handle(m['data']));
  }

  void handle(Object? data) {
    final release = EntryPinRelease.fromCoreEvent(data);
    if (release == null) return;
    _log('MeowX: ${release.logLine}');
    unawaited(ref.read(entryOverridesProvider.notifier).refresh(force: true));
    if (_foreground()) _show(release);
  }

  void dispose() {
    unawaited(_sub?.cancel());
  }
}

final entryPinNoticesProvider = Provider<EntryPinNotices>((ref) {
  final notices = EntryPinNotices(ref)..start();
  ref.onDispose(notices.dispose);
  return notices;
});
