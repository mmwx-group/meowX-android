import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:meowx/common/identity.dart';

/// 「法律声明」里的许可说明与源码地址；许可页的页眉也用它。
const _legalese =
    'MeowX 客户端与 ${AppIdentity.coreName} 内核（meowX-core-rs） 都以 GPL-3.0 发布，可依该许可证复制、修改和再分发。'
    '客户端包含源自 Bettbox 和 FlClash 的代码。';
const _androidSources =
    'Android 客户端源码随 release APK 提供。用 ZIP 工具打开安装包，解压 assets/source/android-client.zip，'
    '再把包内 assets/flutter_assets/assets/ 复制到源码根目录的 assets/。本次内核提交见 SOURCE.json 的 coreCommit。';
const _coreSources =
    '本地测试版使用随附的内核源码包，合入后可访问以下版本。\n'
    '内核源码（eece42e） https://github.com/mmwx-group/meowX-core-rs/tree/eece42e6662af3cc884cb2269eae9ebf1bd74e98';

String get meowLegalese {
  final source = defaultTargetPlatform == TargetPlatform.android
      ? _androidSources
      : 'Windows 和 Linux 使用下方内核提交。桌面端构建说明见客户端源码中的 SOURCE.md。';
  return '$_legalese\n$source\n$_coreSources';
}

const _app = ['MeowX'];
const _chromiumLicenses = 'core/chromium-net/licenses/';

/// 把客户端与内核的许可证、第三方声明登记到 Flutter 的许可页。
/// Flutter 自己和各个 Dart 包的许可证由框架登记，不用管。
///
/// 除了逐个 Rust 包的许可证，其余都归在「MeowX」一项下：许可页有几百项，只有最先登记的那项排在最前面。
void registerMeowLicenses() =>
    LicenseRegistry.addLicense(() => meowLicenses(rootBundle));

/// 只在打开许可页时读取。文件不进 rootBundle 的缓存，免得 800 KB 的正文一直占着内存。
@visibleForTesting
Stream<LicenseEntry> meowLicenses(AssetBundle bundle) async* {
  Future<String> read(String path) => bundle.loadString(path, cache: false);

  yield TitledLicenseEntry(_app, '客户端的第三方声明', await read('NOTICE.md'));
  yield TitledLicenseEntry(_app, '内核的第三方声明', await read('core/NOTICE.md'));
  yield TitledLicenseEntry(
    _app,
    '客户端与内核的许可证：GPL-3.0',
    await read('core/LICENSE'),
  );

  yield TitledLicenseEntry(
    _app,
    '内核 naive 出站：Chromium',
    await read('core/chromium-net/LICENSE'),
  );
  final manifest = await AssetManifest.loadFromAssetBundle(bundle);
  final files =
      manifest
          .listAssets()
          .where((path) => path.startsWith(_chromiumLicenses))
          .toList()
        ..sort();
  for (final path in files) {
    final name = path
        .substring(_chromiumLicenses.length)
        .replaceFirst(RegExp(r'\.txt$'), '');
    yield TitledLicenseEntry(_app, '内核 naive 出站：$name', await read(path));
  }

  // 约 800 KB：在后台 isolate 里拆开，点开某个包时只排它自己的几段
  final crates = await compute(
    parseCrateLicenses,
    await read('core/THIRD_PARTY_LICENSES.txt'),
  );
  yield TitledLicenseEntry(_app, '内核的 Rust 依赖清单', crates.index);
  for (final (packages, text) in crates.licenses) {
    yield LicenseEntryWithLineBreaks(packages, text);
  }
}

typedef CrateLicenses = ({String index, List<(List<String>, String)> licenses});

/// 拆开内核的 `THIRD_PARTY_LICENSES.txt`：开头是依赖清单，后面每段正文前有一行「适用于：包 版本、包 版本」，
/// 上下各一行 78 个等号（格式见内核的 `scripts/third_party_licenses.py`）。
CrateLicenses parseCrateLicenses(String text) {
  final heading = RegExp(r'^={78}\n适用于：(.+)\n={78}\n', multiLine: true);
  final headings = heading.allMatches(text).toList();
  if (headings.isEmpty) {
    throw const FormatException('THIRD_PARTY_LICENSES.txt 的格式变了');
  }
  return (
    // 清单每行一个包；许可页会把连续的行并成一段，隔一个空行才各占一行
    index: text
        .substring(0, headings.first.start)
        .trim()
        .replaceAll(RegExp(r'\n+'), '\n\n'),
    licenses: [
      for (final (i, match) in headings.indexed)
        (
          // 注明 Rust，免得和同名的 Dart 包（crypto、http 等）混成一项
          [for (final package in match[1]!.split('、')) '$package（Rust）'],
          text
              .substring(
                match.end,
                i + 1 < headings.length ? headings[i + 1].start : text.length,
              )
              .trim(),
        ),
    ],
  );
}

/// 正文前加一行居中的标题：同一项下有好几份许可证时，看得出哪份是谁的。
class TitledLicenseEntry extends LicenseEntry {
  const TitledLicenseEntry(this.packages, this.title, this.text);

  @override
  final List<String> packages;
  final String title;
  final String text;

  @override
  Iterable<LicenseParagraph> get paragraphs => [
    LicenseParagraph(title, LicenseParagraph.centeredIndent),
    ...LicenseEntryWithLineBreaks(packages, text).paragraphs,
  ];
}
