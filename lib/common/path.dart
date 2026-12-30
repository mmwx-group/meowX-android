import 'dart:io';

import 'package:meowx/common/common.dart';

import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

class AppPath {
  static AppPath? _instance;
  Directory? _dataDir;
  Directory? _downloadDir;
  Directory? _tempDir;
  final String appDirPath = dirname(Platform.resolvedExecutable);

  /// MeowX Windows 便携版（程序目录带 `portable` 标记文件）；更新检查据此选便携 zip
  bool get isPortable =>
      system.isWindows && File(join(appDirPath, 'portable')).existsSync();

  AppPath._internal();

  // 按需查询，只缓存成功的结果。目录不可用时让本次调用失败，下次启动可直接重试。
  Future<Directory> _resolveDataDir() async {
    if (isPortable) {
      return Directory(join(appDirPath, 'data')).create(recursive: true);
    }
    final support = await getApplicationSupportDirectory();
    if (system.isWindows && AppIdentity.isDev) {
      return Directory(join(support.parent.path, AppIdentity.dataDirName));
    }
    return support;
  }

  Future<Directory> _resolveDownloads() async {
    return await getDownloadsDirectory() ??
        await Directory(
          join(await homeDirPath, 'Downloads'),
        ).create(recursive: true);
  }

  factory AppPath() {
    _instance ??= AppPath._internal();
    return _instance!;
  }

  String get executableExtension {
    return system.isWindows ? '.exe' : '';
  }

  String get executableDirPath {
    final currentExecutablePath = Platform.resolvedExecutable;
    return dirname(currentExecutablePath);
  }

  String get corePath {
    final devWorkspacePath = _devWorkspacePath;
    if (devWorkspacePath != null) {
      final corePath = join(
        devWorkspacePath,
        'libclash',
        'windows',
        '${AppIdentity.coreExecutableName}$executableExtension',
      );
      if (File(corePath).existsSync()) {
        return corePath;
      }
    }

    return join(
      executableDirPath,
      '${AppIdentity.coreExecutableName}$executableExtension',
    );
  }

  String get helperPath {
    final devWorkspacePath = _devWorkspacePath;
    if (devWorkspacePath != null) {
      final helperPath = join(
        devWorkspacePath,
        'libclash',
        'windows',
        '$appHelperService$executableExtension',
      );
      if (File(helperPath).existsSync()) {
        return helperPath;
      }
    }

    return join(executableDirPath, '$appHelperService$executableExtension');
  }

  String? get _devWorkspacePath {
    if (!system.isWindows || !AppIdentity.isDev) return null;
    var directory = Directory(executableDirPath);
    for (var depth = 0; depth < 8; depth++) {
      final pubspecPath = join(directory.path, 'pubspec.yaml');
      if (File(pubspecPath).existsSync()) return directory.path;

      final parent = directory.parent;
      if (parent.path == directory.path) break;
      directory = parent;
    }

    return null;
  }

  Future<String> get downloadDirPath async {
    final directory = _downloadDir ??= await _resolveDownloads();
    return directory.path;
  }

  Future<String> get homeDirPath async {
    final directory = _dataDir ??= await _resolveDataDir();
    return directory.path;
  }

  Future<String> get configFilePath async {
    return join(await homeDirPath, 'config.yaml');
  }

  Future<String> get lockFilePath async {
    return join(await homeDirPath, '${AppIdentity.dataDirName}.lock');
  }

  Future<String> get controlSocketPath async {
    return join(await homeDirPath, '${AppIdentity.dataDirName}.control.sock');
  }

  Future<String> get controlPortFilePath async {
    return join(await homeDirPath, '${AppIdentity.dataDirName}.control.port');
  }

  Future<String> get appConfigPath async {
    return join(await homeDirPath, 'config.json');
  }

  Future<String> get ipCacheFilePath async {
    final tempDirectory = await tempPath;
    return join(tempDirectory, 'ip_cache.json');
  }

  Future<String> get helperAuthKeyPath async {
    return join(await homeDirPath, 'helper_auth.key');
  }

  Future<String> get profilesPath async {
    return join(await homeDirPath, profilesDirectoryName);
  }

  Future<String> getProfilePath(String id) async {
    final directory = await profilesPath;
    return join(directory, '$id.yaml');
  }

  Future<String> getProvidersDirPath(String id) async {
    final directory = await profilesPath;
    return join(directory, 'providers', id);
  }

  Future<String> getProvidersFilePath(
    String id,
    String type,
    String url,
  ) async {
    final directory = await profilesPath;
    return join(directory, 'providers', id, type, url.toMd5());
  }

  Future<String> get tempPath async {
    final directory = _tempDir ??= await getTemporaryDirectory();
    return directory.path;
  }

  Future<String> get uiPath async {
    return join(await homeDirPath, 'ui');
  }
}

final appPath = AppPath();
