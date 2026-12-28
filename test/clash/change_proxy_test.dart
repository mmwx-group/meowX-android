import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/clash/clash.dart';
import 'package:meowx/controller.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/models/models.dart';
import 'package:meowx/providers/providers.dart';

class _Settings extends AppSetting {
  _Settings(this.close);
  final bool close;

  @override
  AppSettingProps build() => AppSettingProps(closeConnections: close);

  @override
  void onUpdate(AppSettingProps value) {}
}

class _IpChecks extends CheckIpNum {
  @override
  int build() => 0;

  @override
  void onUpdate(int value) {}
}

class _Capture extends ClashService {
  final calls = <ActionMethod>[];
  final payloads = <dynamic>[];
  bool fail = false;

  @override
  Future<T> invoke<T>({
    required ActionMethod method,
    dynamic data,
    Duration? timeout,
    bool lifecycle = false,
    FutureOr<T> Function()? onTimeout,
    T? defaultValue,
  }) async {
    calls.add(method);
    payloads.add(data);
    if (fail) throw StateError('selection failed');
    return (method == ActionMethod.changeProxy ? '' : true) as T;
  }
}

void main() {
  for (final close in [false, true]) {
    testWidgets('桌面切换只发送一次请求，关闭旧连接设置为 $close', (tester) async {
      final methods = _Capture();
      final previous = clashCore.clashInterface;
      addTearDown(() => clashCore.clashInterface = previous);
      clashCore.clashInterface = methods;
      late AppController controller;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingProvider.overrideWith(() => _Settings(close)),
            checkIpNumProvider.overrideWith(_IpChecks.new),
          ],
          child: Consumer(
            builder: (context, ref, child) {
              controller = AppController(context, ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await controller.changeProxy(groupName: 'pick', proxyName: 'h');
      expect(methods.calls, [ActionMethod.changeProxy]);
      expect(jsonDecode(methods.payloads.single as String), {
        'group-name': 'pick',
        'proxy-name': 'h',
        if (close) 'close-previous': true,
      });
      methods.fail = true;
      await expectLater(
        controller.changeProxy(groupName: 'pick', proxyName: 'x'),
        throwsStateError,
      );
      expect(methods.calls, [
        ActionMethod.changeProxy,
        ActionMethod.changeProxy,
      ]);
      methods.fail = false;
      await clashCore.closeConnections();
      expect(methods.calls.last, ActionMethod.closeConnections);
      expect(methods.payloads.last, isNull);
    });
  }
}
