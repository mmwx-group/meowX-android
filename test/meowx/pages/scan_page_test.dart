import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/pages/scan/scan_page.dart';

void main() {
  testWidgets('拒绝相机权限后仍可从相册选择电视二维码', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const app = MethodChannel('app');
    const scanner = MethodChannel('dev.steenbakker.mobile_scanner/scanner/method');
    const events = MethodChannel('dev.steenbakker.mobile_scanner/scanner/event');
    messenger.setMockMethodCallHandler(app, (call) async => call.method == 'hasCameraPermission' ? false : null);
    messenger.setMockMethodCallHandler(
      scanner,
      (call) async => switch (call.method) {
        'state' => 0,
        'request' => false,
        _ => null,
      },
    );
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() {
      for (final channel in [app, scanner, events]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    await tester.pumpWidget(const MaterialApp(home: MeowScanPage()));
    await tester.pumpAndSettle();
    expect(find.text('相机权限被拒绝'), findsOneWidget);
    expect(find.text('从相册选择').hitTestable(), findsOneWidget);
    expect(find.byTooltip('手电筒'), findsNothing);
  });
}
