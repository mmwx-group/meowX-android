import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/state/connection.dart';
import 'package:meowx/models/models.dart';
import 'package:meowx/providers/providers.dart';
import 'package:meowx/state.dart';

class _Config extends PatchClashConfig {
  _Config(this.saved);
  final bool saved;
  @override
  ClashConfig build() => ClashConfig(tun: Tun(enable: saved));
  @override
  void onUpdate(ClashConfig value) {}
}

void main() {
  final start = DateTime(2026, 12, 28);
  late ProviderContainer scope;
  late PatchClashConfig config;

  void setup({bool saved = false, bool running = true}) {
    final before = globalState.startTime;
    globalState.startTime = running ? start : null;
    addTearDown(() => globalState.startTime = before);
    scope = ProviderContainer(
      overrides: [patchClashConfigProvider.overrideWith(() => _Config(saved))],
    );
    addTearDown(scope.dispose);
    scope.listen(tunEnabledProvider, (_, _) {});
    config = scope.read(patchClashConfigProvider.notifier);
  }

  void toggle(bool value) => scope.read(takeoverProvider).setTun(value);
  bool enabled() => scope.read(tunEnabledProvider);

  test('运行中手动打开，失败后只回退开关，保留严格路由并可重试', () {
    setup();
    toggle(true);
    final rollback = config.takeTunEnableRollback();
    expect(rollback, isNotNull);
    config.updateState((s) => s.copyWith.tun(strictRoute: true));
    rollback!();
    expect(enabled(), isFalse);
    expect(scope.read(patchClashConfigProvider).tun.strictRoute, isTrue);
    toggle(true);
    expect(config.takeTunEnableRollback(), isNotNull);
    expect(enabled(), isTrue);
  });

  test('设备上已有的开启偏好不因其他字段变更而回退', () {
    setup(saved: true);
    config.updateState((s) => s.copyWith.tun(mtu: 1500));
    expect(config.takeTunEnableRollback(), isNull);
    expect(enabled(), isTrue);
  });

  test('停机时仅设置下一次连接偏好', () {
    setup(running: false);
    toggle(true);
    globalState.startTime = start;
    expect(config.takeTunEnableRollback(), isNull);
    expect(enabled(), isTrue);
  });

  test('成功时不用回退，下一次更新不能复用旧回退', () {
    setup();
    toggle(true);
    expect(config.takeTunEnableRollback(), isNotNull);
    expect(config.takeTunEnableRollback(), isNull);
    expect(enabled(), isTrue);
  });

  test('关开后的迟到失败不影响新请求', () {
    setup();
    toggle(true);
    final old = config.takeTunEnableRollback()!;
    toggle(false);
    toggle(true);
    final current = config.takeTunEnableRollback()!;
    old();
    expect(enabled(), isTrue);
    current();
    expect(enabled(), isFalse);
  });

  test('重连后旧回包不能改变新会话的设置', () {
    setup();
    toggle(true);
    final old = config.takeTunEnableRollback()!;
    globalState.startTime = start.add(const Duration(seconds: 1));
    old();
    expect(enabled(), isTrue);
  });
}
