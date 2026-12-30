import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/common/path.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.home);
  final String home;
  int calls = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    if (++calls == 1) throw const FileSystemException('unavailable');
    return home;
  }

  @override
  Future<String?> getDownloadsPath() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('数据目录失败不会卡在首帧前，修复后可以重试', () async {
    final dir = await Directory.systemTemp.createTemp('meowx-path-');
    final original = PathProviderPlatform.instance;
    final paths = _Paths(dir.path);
    PathProviderPlatform.instance = paths;
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await dir.delete(recursive: true);
    });
    await expectLater(
      appPath.homeDirPath.timeout(const Duration(seconds: 2)),
      throwsA(isA<FileSystemException>()),
    );
    expect(await appPath.homeDirPath, dir.path);
    expect(await Directory(await appPath.downloadDirPath).exists(), isTrue);
    expect(paths.calls, 2);
  });
}
