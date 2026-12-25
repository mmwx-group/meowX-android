import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/app/licenses.dart';

void main() {
  test('内核依赖汇总：清单里的每个包都有许可证正文', () {
    final text = File('core/THIRD_PARTY_LICENSES.txt').readAsStringSync();
    final parsed = parseCrateLicenses(text);
    final listed = [
      for (final line in text.substring(0, text.indexOf('=' * 78)).split('\n'))
        if (line.startsWith('  ')) '${line.trim().split(' — ').first}（Rust）',
    ];
    final count = int.parse(RegExp(r'共 (\d+) 个包').firstMatch(text)![1]!);
    expect(listed, hasLength(count));
    expect({for (final (packages, _) in parsed.licenses) ...packages}, listed.toSet());
    for (final (packages, body) in parsed.licenses) {
      expect(body, isNotEmpty, reason: '$packages');
      expect(body, isNot(contains('\n适用于：')), reason: '$packages');
    }
  });

  test('汇总文件格式变了要报错，不能悄悄少显示', () {
    expect(() => parseCrateLicenses('没有正文'), throwsFormatException);
  });

  testWidgets('许可页：客户端、内核、Chromium 的声明都在「MeowX」一项里，Rust 包各占一项', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final entries = (await tester.runAsync(() => meowLicenses(rootBundle).toList()))!;
    // 单个条目不能太大：许可页在界面线程上给一个条目排段落
    for (final entry in entries) {
      final size = entry.paragraphs.fold(0, (sum, paragraph) => sum + paragraph.text.length);
      expect(size, lessThan(60 * 1024), reason: '${entry.packages.first} $size');
    }
    LicenseRegistry.reset();
    LicenseRegistry.addLicense(() => Stream.fromIterable(entries));

    await tester.pumpWidget(
      const MaterialApp(
        home: LicensePage(applicationName: 'MeowX', applicationLegalese: meowLegalese),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('都以 GPL-3.0 发布'), findsOneWidget);
    expect(find.textContaining('https://github.com/mmwx-group/meowX-android'), findsOneWidget);
    expect(find.textContaining('https://github.com/mmwx-group/meowX-core-rs'), findsOneWidget);
    expect(
      tester.widget<ListTile>(find.byType(ListTile).first).title,
      isA<Text>().having((t) => t.data, 'data', 'MeowX'),
    );

    Future<void> open(String package, List<String> expected) async {
      final list = find.byType(Scrollable).last;
      final tile = find.widgetWithText(ListTile, package);
      await tester.scrollUntilVisible(tile, 600, scrollable: list, maxScrolls: 200);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      for (final text in expected) {
        await tester.scrollUntilVisible(
          find.textContaining(RegExp(text)),
          500,
          scrollable: find.byType(Scrollable).last,
          maxScrolls: 300,
        );
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    await open('MeowX', [
      r'^客户端的第三方声明$',
      '^MeowX（Android / Windows / Linux 客户端）以 GNU General Public License',
      r'^内核的第三方声明$',
      '^meowX-core-rs（MeowX 的跨平台 Rust 代理内核）',
      r'^客户端与内核的许可证：GPL-3\.0$',
      for (final name in ['Chromium', 'abseil', 'boringssl', 'go', 'icu', 'modp_b64', 'quiche', 'url_parse'])
        '^内核 naive 出站：$name\$',
      r'^内核的 Rust 依赖清单$',
      '^zmij ',
    ]);
    final zmij = entries.expand((entry) => entry.packages).firstWhere((name) => name.startsWith('zmij '));
    await open(zmij, ['Permission is hereby granted']);
  });
}
