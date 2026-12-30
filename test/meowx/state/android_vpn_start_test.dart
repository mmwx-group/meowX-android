import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/state.dart';

void main() {
  final state = GlobalState();
  setUp(
    () => state.startTime = DateTime.now().subtract(const Duration(seconds: 1)),
  );
  tearDown(() => state.startTime = null);

  test('Android 拒绝启动会清掉运行时间并关闭已经启动的监听', () async {
    for (final result in [false, null]) {
      var stops = 0;
      state.startTime = DateTime.now();
      await expectLater(
        state.startAndroidVpn(() async => result, () async {
          stops++;
        }),
        throwsStateError,
      );
      expect(stops, 1);
      expect(state.startTime, isNull);
    }
  });

  test('回滚出错仍报告最初的服务错误', () async {
    final failure = PlatformException(code: 'VPN_START');
    await expectLater(
      state.startAndroidVpn(
        () async => throw failure,
        () async => throw StateError('stop'),
      ),
      throwsA(same(failure)),
    );
    expect(state.isStart, isFalse);
  });

  test('启动请求已接受时保留监听和运行时间', () async {
    await state.startAndroidVpn(() async => true, () async => fail('不应停止'));
    expect(state.isStart, isTrue);
  });
}
