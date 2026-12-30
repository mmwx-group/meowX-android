import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/common/portable_preferences.dart';
import 'package:meowx/common/preferences.dart';
import 'package:meowx/models/models.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';

class _Paths extends PathProviderWindows {
  _Paths(this.root);

  final Directory root;
  @override
  Future<String> getApplicationSupportPath() async => root.path;
}

class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore(this.error) : super.empty();
  final Object error;

  @override
  Future<Map<String, Object>> getAll() async => throw error;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Paths paths;
  late File installed;
  late File portable;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('meowx-restore-');
    paths = _Paths(root);
    installed = File(path.join(root.path, 'shared_preferences.json'));
    portable = File(path.join(root.path, 'data', 'preferences.json'));
    final oldPaths = PathProviderPlatform.instance;
    final oldStore = SharedPreferencesStorePlatform.instance;
    PathProviderPlatform.instance = paths;
    addTearDown(() async {
      PathProviderPlatform.instance = oldPaths;
      SharedPreferencesStorePlatform.instance = oldStore;
      SharedPreferences.resetStatic();
      await root.delete(recursive: true);
    });
  });
  setUp(() async {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = SharedPreferencesWindows()
      ..pathProvider = paths;
    await portable.parent.create(recursive: true);
  });
  tearDown(() async {
    await for (final entry in root.list()) {
      await entry.delete(recursive: true);
    }
  });

  for (final isPortable in [false, true]) {
    for (final damaged in [
      utf8.encode('{"flutter.config":"truncated'),
      <int>[0x7b, 0x22, 0xe4, 0xb8],
      utf8.encode(
        isPortable ? '{"flutter.bad":["ok", 3]}' : '{"flutter.bad":null}',
      ),
    ]) {
      test(
        '${isPortable ? '便携版' : '安装版'}隔离损坏的首选项并保留配置 ${damaged.length}',
        () async {
          if (isPortable) {
            SharedPreferencesStorePlatform.instance =
                WindowsFilePreferences.portable(root.path);
          }
          final active = isPortable ? portable : installed;
          final other = isPortable ? installed : portable;
          await active.writeAsBytes(damaged);
          await other.writeAsString('other');
          final previous = File('${active.path}.corrupt-previous');
          await previous.writeAsString('do not overwrite');
          final config = File(path.join(root.path, 'config.json'));
          const original =
              '{"currentProfileId":"saved","appSetting":{"autoLaunch":true}}';
          await config.writeAsString(original);
          final prefs = Preferences.forPlatform(windows: true);

          expect(await prefs.isInit, isTrue);
          expect(prefs.recoveredWindowsPreferences, isTrue);
          expect((await prefs.getConfig())?.currentProfileId, 'saved');
          expect(await config.readAsString(), original);
          expect(await previous.readAsString(), 'do not overwrite');
          expect(await other.readAsString(), 'other');
          final backup = await active.parent
              .list()
              .where(
                (entry) =>
                    entry.path.startsWith('${active.path}.corrupt-') &&
                    entry.path != previous.path,
              )
              .single;
          expect(await File(backup.path).readAsBytes(), damaged);

          // 再启动时仍用原插件，能读取本次恢复后写入的值。
          SharedPreferences.resetStatic();
          SharedPreferencesStorePlatform.instance = isPortable
              ? WindowsFilePreferences.portable(root.path)
              : (SharedPreferencesWindows()..pathProvider = paths);
          expect(
            (await SharedPreferences.getInstance()).getBool('autoLaunch'),
            isTrue,
          );
        },
      );
    }
  }

  test('隔离损坏的值后仍可用完整的配置镜像恢复缺失的文件', () async {
    final original = jsonEncode(
      Config(themeProps: defaultThemeProps, currentProfileId: 'from-backup'),
    );
    await installed.writeAsString(
      jsonEncode({
        'flutter.bad': null,
        'flutter.good': 'keep',
        'flutter.config': original,
      }),
    );
    final prefs = Preferences.forPlatform(windows: true);
    expect(await prefs.isInit, isTrue);
    expect(prefs.recoveredWindowsPreferences, isTrue);
    expect((await prefs.getConfig())?.currentProfileId, 'from-backup');
    expect((await SharedPreferences.getInstance()).getString('good'), 'keep');
    final restored = File(path.join(root.path, 'config.json'));
    expect(
      jsonDecode(await restored.readAsString())['currentProfileId'],
      'from-backup',
    );
  });

  test('配置路径暂时不可读时提示重试，不用旧镜像覆盖', () async {
    final file = File(path.join(root.path, 'config.json'));
    await Directory(file.path).create();
    final prefs = Preferences.forPlatform(windows: true);
    await expectLater(prefs.getConfig(), throwsA(isA<FileSystemException>()));
    await Directory(file.path).delete();
    await file.writeAsString('{"currentProfileId":"retry"}');
    expect((await prefs.getConfig())?.currentProfileId, 'retry');
  });

  test('两个旧键类型错误不影响其余偏好或配置读写', () async {
    await installed.writeAsString(
      '{"flutter.autoLaunch":"old","flutter.clash_config":12,"flutter.good":"keep"}',
    );
    final config = Config(
      themeProps: defaultThemeProps,
      currentProfileId: 'saved',
    );
    await File(
      path.join(root.path, 'config.json'),
    ).writeAsString(jsonEncode(config));
    final prefs = Preferences.forPlatform(windows: true);
    expect(await prefs.getClashConfig(), isNull);
    expect((await prefs.getConfig())?.currentProfileId, 'saved');
    expect(prefs.recoveredWindowsPreferences, isFalse);
    final instance = await SharedPreferences.getInstance();
    expect(instance.getBool('autoLaunch'), isFalse);
    await instance.setString('autoLaunch', 'legacy');
    expect(await prefs.saveConfig(config), isTrue);
    expect(instance.getBool('autoLaunch'), isFalse);
    expect(instance.getString('good'), 'keep');
  });

  test('插件出错但磁盘内容有效时不移动文件', () async {
    const valid = '{"flutter.flag":true,"flutter.l":["one","two"]}';
    await installed.writeAsString(valid);
    SharedPreferencesStorePlatform.instance = _FailingStore(
      const FormatException('other'),
    );
    final prefs = Preferences.forPlatform(windows: true);
    expect(await prefs.isInit, isFalse);
    expect(await installed.readAsString(), valid);
  });

  test('文件访问被拒绝时不做恢复', () async {
    await installed.writeAsString('{');
    SharedPreferencesStorePlatform.instance = _FailingStore(
      FileSystemException('denied', installed.path, const OSError('denied', 5)),
    );
    final prefs = Preferences.forPlatform(windows: true);
    expect(await prefs.isInit, isFalse);
    expect(await installed.readAsString(), '{');
  });

  test('其他平台不操作 Windows 首选项文件', () async {
    await installed.writeAsString('{');
    final prefs = Preferences.forPlatform(windows: false);
    expect(await prefs.isInit, isFalse);
    expect(await installed.readAsString(), '{');
  });
}
