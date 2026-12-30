import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/app/startup_failure.dart';

void main() {
  testWidgets('内核加载失败可在主界面初始化之前显示，重试不会并发启动', (tester) async {
    var calls = 0;
    final attempt = Completer<void>();
    await tester.pumpWidget(
      StartupFailure(
        message: '无法加载内核',
        retry: () {
          calls++;
          return attempt.future;
        },
      ),
    );
    expect(find.text('无法加载内核'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(calls, 1);
    attempt.complete();
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
  });
}
