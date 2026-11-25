import 'dart:convert';
import 'dart:io';

import 'package:bett_box/common/preferences.dart';
import 'package:bett_box/models/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
  @override
  Future<String?> getDownloadsPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('concurrent saves persist the last complete configuration', () async {
    final directory = await Directory.systemTemp.createTemp(
      'meowx-preferences-',
    );
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await directory.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    final config = Config(themeProps: defaultThemeProps);
    final writes = await Future.wait(
      List.generate(
        16,
        (i) => preferences.saveConfig(
          config.copyWith(currentProfileId: 'profile-$i'),
        ),
      ),
    );
    expect(writes, everyElement(isTrue));
    final data = await File('${directory.path}/config.json').readAsString();
    expect(jsonDecode(data)['currentProfileId'], 'profile-15');
    expect((await preferences.getConfig())?.currentProfileId, 'profile-15');
    expect(
      await directory.list().where((entry) => entry is Directory).isEmpty,
      isTrue,
    );
  });
}
