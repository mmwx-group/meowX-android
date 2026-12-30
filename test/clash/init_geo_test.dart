import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/clash/core.dart';
import 'package:meowx/common/constant.dart';
import 'package:path/path.dart';

class _Assets extends CachingAssetBundle {
  final loaded = <String>[];
  String? empty;
  Future<void> Function()? beforeLoad;

  @override
  Future<ByteData> load(String key) async {
    await beforeLoad?.call();
    loaded.add(basename(key));
    if (basename(key) == empty) return ByteData(0);
    return ByteData.sublistView(Uint8List.fromList([9, 1, 2, 3, 9]), 1, 4);
  }
}

void main() {
  late Directory home;
  late _Assets assets;
  File file(String name) => File(join(home.path, name));
  Future<void> init() => ClashCore.initGeo(directory: home, bundle: assets);
  const marker = '.geodata-metacubex';

  setUp(() async {
    home = await Directory.systemTemp.createTemp('meowx-geo-');
    assets = _Assets();
  });

  tearDown(() async {
    await home.delete(recursive: true);
  });

  test('首次迁移替换旧库，之后保留用户更新并补齐缺失和空文件', () async {
    await file(mmdbFileName).writeAsString('legacy');
    await file('BundleMRS.7z').create();
    await init();
    expect(await file(mmdbFileName).readAsBytes(), [1, 2, 3]);
    expect(await file('BundleMRS.7z').exists(), isFalse);
    expect(await file(marker).exists(), isTrue);

    assets.loaded.clear();
    await file(mmdbFileName).writeAsString('custom');
    await file(geoSiteFileName).writeAsBytes([]);
    await file(asnFileName).delete();
    await init();
    await init();
    expect(assets.loaded, [geoSiteFileName, asnFileName]);
    expect(await file(mmdbFileName).readAsString(), 'custom');
    expect(await file(geoSiteFileName).readAsBytes(), [1, 2, 3]);
    expect(await file(asnFileName).readAsBytes(), [1, 2, 3]);
  });

  test('内置资源不完整时传出错误，保留旧库且允许下次重试', () async {
    await file(mmdbFileName).writeAsString('old');
    assets.empty = geoSiteFileName;
    await expectLater(init(), throwsStateError);
    expect(await file(mmdbFileName).readAsString(), 'old');
    expect(await file(marker).exists(), isFalse);
    expect(await home.list().where((e) => e is Directory).isEmpty, isTrue);
    assets.empty = null;
    await init();
    expect(await file(marker).exists(), isTrue);
  });

  test('写入目标不可用时返回文件错误，修复后可重试', () async {
    final conflict = await Directory(file(mmdbFileName).path).create();
    await expectLater(init(), throwsA(isA<FileSystemException>()));
    expect(await file(marker).exists(), isFalse);
    await conflict.delete();
    await init();
    expect(await file(mmdbFileName).readAsBytes(), [1, 2, 3]);
  });

  test('迁移标记无法写入不阻止启动', () async {
    assets.beforeLoad = () async {
      await Directory(file(marker).path).create();
    };
    await init();
    expect(await file(asnFileName).readAsBytes(), [1, 2, 3]);
    await file(mmdbFileName).writeAsString('custom');
    await init();
    expect(await file(mmdbFileName).readAsString(), 'custom');
  });

  test('界面与服务同时初始化各自写入完整资源', () async {
    await Future.wait([init(), init()]);
    expect(await file(asnFileName).readAsBytes(), [1, 2, 3]);
    expect(await home.list().where((e) => e is Directory).isEmpty, isTrue);
  });
}
