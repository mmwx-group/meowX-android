import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/app/licenses.dart';

void main() {
  const pin = '46480d6bffbf0942f2ad44e23e3dce29322d1ab4';
  const source = 'https://github.com/mmwx-group/meowX-rust-core/tree/$pin';

  testWidgets(
    'Windows 和 Linux 法律声明展示实际构建的公开内核提交',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAboutDialog(
                context: context,
                applicationName: 'MeowX',
                applicationLegalese: meowLegalese,
              ),
              child: const Text('法律声明'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('法律声明'));
      await tester.pumpAndSettle();
      expect(find.textContaining(source), findsOneWidget);
      expect(find.textContaining('android-client.zip'), findsNothing);
      expect(find.textContaining('.bundle'), findsNothing);
      expect(find.textContaining('SOURCE.md'), findsOneWidget);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  test('内核版本和公开源码链接与打包用的子模块一致', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final file in [
      'NOTICE.md',
      if (File('README.md').existsSync()) 'README.md',
      'SOURCE.md',
    ]) {
      final text = File(file).readAsStringSync();
      expect(text, contains(pin));
      expect(text, contains(source));
    }
    if (File('scripts/android_source.py').existsSync()) {
      expect(
        File('scripts/android_source.py').readAsStringSync(),
        contains("PIN = '$pin'"),
      );
    }
    expect(meowLegalese, contains(source));
    const client = 'assets/source/android-client.zip';
    const resources = 'assets/flutter_assets/assets/';
    final notice = File('NOTICE.md').readAsStringSync();
    for (final text in [notice, meowLegalese]) {
      expect(text, contains(client));
      expect(text, contains(resources));
      expect(text, contains('SOURCE.json'));
      expect(text, contains('coreCommit'));
      expect(text, isNot(contains('github.com/mmwx-group/meowX-android')));
    }
    expect(meowLegalese, contains(pin.substring(0, 7)));
    if (FileSystemEntity.typeSync('.git') != FileSystemEntityType.notFound) {
      final recorded = Process.runSync('git', ['rev-parse', 'HEAD:core']);
      expect(recorded.exitCode, 0);
      expect(
        recorded.stdout.toString().trim(),
        pin,
        reason: '更换内核时请核对并同步公开源码地址',
      );
    }
    if (FileSystemEntity.typeSync('core/.git') !=
        FileSystemEntityType.notFound) {
      final actual = Process.runSync('git', [
        '-C',
        'core',
        'rev-parse',
        'HEAD',
      ]);
      expect(actual.exitCode, 0);
      expect(actual.stdout.toString().trim(), pin, reason: '本地内核与声明版本不一致');
    }
  });

  test('内核依赖汇总：清单里的每个包都有许可证正文', () {
    final text = File('core/THIRD_PARTY_LICENSES.txt').readAsStringSync();
    final parsed = parseCrateLicenses(text);
    final listed = [
      for (final line in text.substring(0, text.indexOf('=' * 78)).split('\n'))
        if (line.startsWith('  ')) '${line.trim().split(' — ').first}（Rust）',
    ];
    final count = int.parse(RegExp(r'共 (\d+) 个包').firstMatch(text)![1]!);
    expect(listed, hasLength(count));
    expect({
      for (final (packages, _) in parsed.licenses) ...packages,
    }, listed.toSet());
    for (final (packages, body) in parsed.licenses) {
      expect(body, isNotEmpty, reason: '$packages');
      expect(body, isNot(contains('\n适用于：')), reason: '$packages');
    }
  });

  test('汇总文件格式变了要报错，不能悄悄少显示', () {
    expect(() => parseCrateLicenses('没有正文'), throwsFormatException);
  });

  testWidgets(
    '许可页：客户端、内核、Chromium 的声明都在「MeowX」一项里，Rust 包各占一项',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final entries = (await tester.runAsync(
        () => meowLicenses(rootBundle).toList(),
      ))!;
      // 单个条目不能太大：许可页在界面线程上给一个条目排段落
      for (final entry in entries) {
        final size = entry.paragraphs.fold(
          0,
          (sum, paragraph) => sum + paragraph.text.length,
        );
        expect(
          size,
          lessThan(60 * 1024),
          reason: '${entry.packages.first} $size',
        );
      }
      LicenseRegistry.reset();
      LicenseRegistry.addLicense(() => Stream.fromIterable(entries));

      await tester.pumpWidget(
        MaterialApp(
          home: LicensePage(
            applicationName: 'MeowX',
            applicationLegalese: meowLegalese,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('都以 GPL-3.0 发布'), findsOneWidget);
      expect(
        find.textContaining('https://github.com/mmwx-group/meowX-android'),
        findsNothing,
      );
      expect(
        find.textContaining('assets/source/android-client.zip'),
        findsOneWidget,
      );
      expect(
        find.textContaining('assets/flutter_assets/assets/'),
        findsOneWidget,
      );
      expect(
        find.textContaining('https://github.com/mmwx-group/meowX-rust-core'),
        findsOneWidget,
      );
      expect(
        tester.widget<ListTile>(find.byType(ListTile).first).title,
        isA<Text>().having((t) => t.data, 'data', 'MeowX'),
      );

      Future<void> open(String package, List<String> expected) async {
        final list = find.byType(Scrollable).last;
        final tile = find.widgetWithText(ListTile, package);
        await tester.scrollUntilVisible(
          tile,
          600,
          scrollable: list,
          maxScrolls: 200,
        );
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
        await tester.tap(tile);
        await tester.pumpAndSettle();
        for (final text in expected) {
          final paragraph = find.textContaining(RegExp(text));
          await tester.scrollUntilVisible(
            paragraph,
            500,
            scrollable: find.byType(Scrollable).last,
            maxScrolls: 300,
          );
          // 上一段滚到顶部后先让惰性列表完成布局，防止下一次拖动越过紧随其后的短段落。
          await tester.pumpAndSettle();
          expect(paragraph, findsWidgets, reason: text);
        }
        await tester.pageBack();
        await tester.pumpAndSettle();
      }

      await open('MeowX', [
        r'^客户端的第三方声明$',
        '^MeowX（Android / Windows / Linux 客户端）以 GNU General Public License',
        r'Android 客户端源码随 release APK 提供',
        r'^内核的第三方声明$',
        '^meowX-rust-core（MeowX 的跨平台 Rust 代理内核）',
        r'^客户端与内核的许可证：GPL-3\.0$',
        for (final name in [
          'Chromium',
          'abseil',
          'boringssl',
          'go',
          'icu',
          'modp_b64',
          'quiche',
          'url_parse',
        ])
          '^内核 naive 出站：$name\$',
        r'^内核的 Rust 依赖清单$',
        '^zmij ',
      ]);
      final zmij = entries
          .expand((entry) => entry.packages)
          .firstWhere((name) => name.startsWith('zmij '));
      await open(zmij, ['Permission is hereby granted']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
