import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:meowx/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

import 'constant.dart';
import 'path.dart';
import 'portable_preferences.dart';
import 'print.dart';

class Preferences {
  static Preferences? _instance;
  final _configWrites = Lock();
  final bool _windows;
  Completer<SharedPreferences?> sharedPreferencesCompleter = Completer();
  bool _recoveredWindowsPreferences = false;
  bool get recoveredWindowsPreferences => _recoveredWindowsPreferences;

  Future<bool> get isInit async =>
      await sharedPreferencesCompleter.future != null;

  @visibleForTesting
  Preferences.forPlatform({required bool windows}) : _windows = windows {
    sharedPreferencesCompleter.complete(_open());
  }

  Future<SharedPreferences?> _open() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (error) {
      if (!_windows) return null;
      try {
        if (!await quarantineWindowsPreferences(error)) return null;
        final result = await SharedPreferences.getInstance();
        _recoveredWindowsPreferences = true;
        return result;
      } catch (_) {
        return null;
      }
    }
  }

  factory Preferences() {
    _instance ??= Preferences.forPlatform(windows: Platform.isWindows);
    return _instance!;
  }

  Future<ClashConfig?> getClashConfig() async {
    final preferences = await sharedPreferencesCompleter.future;
    final clashConfigString = preferences?.get(clashConfigKey);
    if (clashConfigString is! String) return null;
    try {
      final clashConfigMap = json.decode(clashConfigString);
      return ClashConfig.fromJson(clashConfigMap);
    } catch (e) {
      commonPrint.log('Failed to parse clash config: ${e.runtimeType}');
      return null;
    }
  }

  Future<Config?> getConfig() async {
    final preferences = await sharedPreferencesCompleter.future;

    // 路径不可用时让启动页提示重试，不能用默认配置覆盖原文件。
    final configFile = File(await appPath.appConfigPath);
    Config? fileConfig;
    try {
      final content = utf8.decode(await configFile.readAsBytes());
      if (content.isNotEmpty) {
        final configMap = json.decode(content);
        fileConfig = Config.compatibleFromJson(configMap);
      }
    } on PathNotFoundException {
      // 首次启动，或只有首选项里的配置镜像。
    } on FileSystemException catch (e) {
      if (_windows) rethrow;
      commonPrint.log('Failed to read config from file: ${e.runtimeType}');
    } catch (e) {
      commonPrint.log('Failed to parse config from file: ${e.runtimeType}');
    }

    Config? prefsConfig;
    try {
      final configString = preferences?.getString(configKey);
      if (configString != null && configString.isNotEmpty) {
        final configMap = json.decode(configString);
        prefsConfig = Config.compatibleFromJson(configMap);
      }
    } catch (e) {
      commonPrint.log(
        'Failed to parse config from preferences: ${e.runtimeType}',
      );
    }

    Config? selectedConfig;
    if (fileConfig != null && prefsConfig != null) {
      if (!recoveredWindowsPreferences &&
          fileConfig.profiles.isEmpty &&
          prefsConfig.profiles.isNotEmpty) {
        selectedConfig = prefsConfig;
        await saveConfig(prefsConfig);
      } else {
        selectedConfig = fileConfig;
      }
    } else {
      selectedConfig = fileConfig ?? prefsConfig;
      if (selectedConfig != null && fileConfig == null) {
        await saveConfig(selectedConfig);
      }
    }

    if (selectedConfig != null) {
      await _syncAutoLaunch(preferences, selectedConfig.appSetting.autoLaunch);
    }
    return selectedConfig;
  }

  Future<void> _syncAutoLaunch(
    SharedPreferences? prefs,
    bool enabled, {
    bool force = false,
  }) async {
    if (prefs == null || (!force && prefs.get('autoLaunch') == enabled)) return;
    try {
      await prefs.setBool('autoLaunch', enabled);
    } catch (e) {
      // 便携版放在只读目录时仍可运行已保存的配置。
      commonPrint.log(
        'Failed to mirror autoLaunch to preferences: ${e.runtimeType}',
      );
    }
  }

  Future<bool> saveConfig(
    Config config,
  ) => _configWrites.synchronized(() async {
    final preferences = await sharedPreferencesCompleter.future;
    // MeowX：桌面端值没变就不写。Windows 上 SharedPreferences 的每次 set 都是「整张表重新编码 + 同步整文件写」
    // （表里还躺着下面那份整份配置的镜像），跑在界面线程；每次存盘本来要写两遍，这样只剩镜像那一遍。
    // get 读的是内存缓存。Android 照旧每次都写：那边是异步落盘、没有这笔开销，
    // 而且开机自启的原生接收器直接读这个键、服务引擎另有一份缓存，不去动它。
    await _syncAutoLaunch(
      preferences,
      config.appSetting.autoLaunch,
      force: Platform.isAndroid,
    );

    final jsonStr = json.encode(config);

    try {
      await preferences?.setString(configKey, jsonStr);
    } catch (e) {
      commonPrint.log(
        'Failed to mirror config to preferences: ${e.runtimeType}',
      );
    }

    try {
      final configFilePath = await appPath.appConfigPath;
      final parent = File(configFilePath).parent;
      await parent.create(recursive: true);
      // Other Flutter engines can save from a separate isolate.
      final staging = await parent.createTemp('.config-');
      try {
        final file = File('${staging.path}/config.json');
        await file.writeAsString(jsonStr, flush: true);
        await file.rename(configFilePath);
      } finally {
        await staging.delete(recursive: true);
      }
      return true;
    } catch (e, stackTrace) {
      commonPrint.log('Failed to save config to file: $e\n$stackTrace');
      return false;
    }
  });

  Future<void> clearClashConfig() async {
    final preferences = await sharedPreferencesCompleter.future;
    preferences?.remove(clashConfigKey);
  }

  Future<void> clearPreferences() => _configWrites.synchronized(() async {
    final sharedPreferencesIns = await sharedPreferencesCompleter.future;
    await sharedPreferencesIns?.clear();
    try {
      final file = File(await appPath.appConfigPath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
    try {
      final ipFile = File(await appPath.ipCacheFilePath);
      if (await ipFile.exists()) {
        await ipFile.delete();
      }
    } catch (_) {}
  });
}

final preferences = Preferences();
