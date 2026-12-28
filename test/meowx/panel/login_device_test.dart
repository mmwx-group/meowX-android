import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/config/subscription_device.dart';
import 'package:meowx/meowx/panel/login_device.dart';
import 'package:meowx/meowx/panel/models.dart';

void main() {
  const base = 'https://panel.test/gate';
  const keyName = 'X-MeowX-Device-Key';
  const platform = 'X-MeowX-Device-Platform';
  RemoteSubscription sub(String path) =>
      RemoteSubscription(name: '样例', filename: 'demo', subscriptionPath: path);
  final key = base64Url.encode(List.filled(32, 7)).replaceAll('=', '');
  late bool current;
  late List<String> urls;
  late List<String> origins;
  late SubscriptionDevices devices;
  late int tokens;

  setUp(() {
    current = true;
    urls = [];
    origins = [];
    tokens = 0;
    devices = SubscriptionDevices((origin) async {
      origins.add(origin);
      return key;
    }, 'android');
  });

  Future<void> run(
    List<String> paths, {
    Future<bool> Function()? enabled,
    Future<String?> Function()? reply,
  }) => registerLoginDevice(
    base: base,
    subscriptions: paths.map(sub),
    devices: devices,
    isCurrent: () => current,
    enabled: enabled ?? () async => true,
    subscriptionToken: () async {
      tokens++;
      return 'sub-token';
    },
    get: (url, headers) async {
      urls.add(url);
      expect(headers, {keyName: key, platform: 'android'});
      return reply == null ? '21' : await reply();
    },
  );

  test('登录后按顺序登记，出现设备 ID 后停止，刷新复用同源身份', () async {
    await run([
      '/x/first',
      '/api/user/package-subscribe?assignment_id=2',
      '/x/last',
    ], reply: () async => urls.length < 2 ? null : '21');
    expect(urls, [
      '$base/x/first',
      '$base/api/user/package-subscribe?assignment_id=2&token=sub-token',
    ]);
    expect(tokens, 1);
    final headers = await devices.headers(urls.first, base, null);
    expect(headers?[keyName], key);
    expect(origins.toSet(), {'https://panel.test'});
  });

  test('旧主控、功能关闭、退出登录和未完成的验证不登记', () async {
    await run(['/x/a'], enabled: () async => false);
    await run(['/x/a'], enabled: () async => throw Exception('unsupported'));
    await run(
      ['/x/a'],
      enabled: () async {
        current = false;
        return true;
      },
    );
    await run(['/x/a'], enabled: () async => fail('不应读取主控能力'));
    expect(urls, isEmpty);
    expect(origins, isEmpty);
  });

  test('手工设备链接和不可信路径不触发登记，已授权短链不取完整令牌', () async {
    await run([
      '/api/user/device-subscribe/?device_token=sample',
      '/x/private?Device_Token=sample',
      '/untrusted',
      '/x/one',
    ]);
    expect(urls, ['$base/x/one']);
    expect(tokens, 0);
    for (final url in [
      '$base/api/user/device-subscribe/?token=a',
      '$base/x/a?device_token=s&Token=t',
    ]) {
      await expectLater(
        devices.headers(url, base, null),
        throwsA(isA<SubscriptionDeviceException>()),
      );
    }
  });

  test('撤销时不去头重试，也不继续切换到其他套餐', () async {
    await expectLater(
      run(
        ['/x/a', '/x/b'],
        reply: () async {
          throw const SubscriptionDeviceException('HTTP 403');
        },
      ),
      throwsA(isA<SubscriptionDeviceException>()),
    );
    expect(urls, ['$base/x/a']);
  });
}
