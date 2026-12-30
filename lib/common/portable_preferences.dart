import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:synchronized/synchronized.dart';

/// The Windows plugin normally stores preferences beside the installed app's
/// roaming profile. A portable runner keeps the Flutter preferences with its data.
void configurePortablePreferences() {
  if (!Platform.isWindows) return;
  final appDir = path.dirname(Platform.resolvedExecutable);
  if (File(path.join(appDir, 'portable')).existsSync()) {
    SharedPreferencesStorePlatform.instance = WindowsFilePreferences.portable(
      appDir,
    );
  }
}

/// 只在 Windows 的 getInstance 失败后调用。先从磁盘重新确认损坏，避免把
/// 插件异常、目录权限问题或别的进程已修复的文件误当成坏数据。
Future<bool> quarantineWindowsPreferences(Object error) async {
  if (error is! FormatException &&
      error is! TypeError &&
      !(error is FileSystemException && error.osError == null)) {
    return false;
  }
  final store = SharedPreferencesStorePlatform.instance;
  // shared_preferences_windows 用的是 path_provider 的支持目录，开发版可能与 appPath 不同。
  final file = store is WindowsFilePreferences
      ? store.file
      : File(
          path.join(
            (await getApplicationSupportDirectory()).path,
            'shared_preferences.json',
          ),
        );
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    return false;
  }
  final bytes = await file.readAsBytes();
  final usable = <String, Object>{};
  try {
    final data = jsonDecode(utf8.decode(bytes));
    if (data is Map<String, dynamic>) {
      for (final entry in data.entries) {
        final value = entry.value;
        if (value is String ||
            value is bool ||
            value is num && value.isFinite ||
            value is List && value.every((item) => item is String)) {
          usable[entry.key] = value;
        }
      }
      if (usable.length == data.length) return false;
    }
  } on FormatException {
    // 截断的 JSON 或 UTF-8。原文件可能含有凭据，不能打印异常里的片段。
  }
  final backup = File(
    '${file.path}.corrupt-${DateTime.now().microsecondsSinceEpoch}-$pid',
  );
  await backup.create(exclusive: true);
  try {
    await file.rename(backup.path);
  } catch (_) {
    await backup.delete();
    rethrow;
  }
  // Windows 插件可能已缓存了包含 null 的 cast 视图，重新 getInstance 仍会
  // 在同一处抛错。本进程改用同路径的文件存储，下次启动继续使用系统插件。
  final replacement = WindowsFilePreferences._(file);
  // JSON 结构完整、只有个别值损坏时，保留其余设置和配置镜像。
  if (usable.isNotEmpty) {
    await replacement._edit((values) {
      for (final entry in usable.entries) {
        values.putIfAbsent(entry.key, () => entry.value);
      }
    });
  }
  SharedPreferencesStorePlatform.instance = replacement;
  return true;
}

class WindowsFilePreferences extends SharedPreferencesStorePlatform {
  WindowsFilePreferences._(this.file);
  WindowsFilePreferences.portable(String appDir)
    : this._(File(path.join(appDir, 'data', 'preferences.json')));
  final File file;
  final _queue = Lock();

  Future<Map<String, Object>> _read() async {
    if (!await file.exists()) return {};
    final raw = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return {
      for (final e in raw.entries)
        if (e.value != null)
          e.key: e.value is List
              ? List<String>.from(e.value as List)
              : e.value as Object,
    };
  }

  Future<bool> _edit(void Function(Map<String, Object>) edit) =>
      _queue.synchronized(() async {
        await file.parent.create(recursive: true);
        final guard = await File('$filePath.lock').open(mode: FileMode.append);
        try {
          await guard.lock(FileLock.blockingExclusive);
          final values = await _read();
          edit(values);
          final pending = File('$filePath.tmp');
          await pending.writeAsString(jsonEncode(values), flush: true);
          await pending.rename(filePath);
        } finally {
          await guard.close();
        }
        return true;
      });

  String get filePath => file.path;

  @override
  Future<Map<String, Object>> getAll() => _queue.synchronized(() async {
    final values = await _read();
    return values..removeWhere((key, _) => !key.startsWith('flutter.'));
  });
  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      _edit((values) => values[key] = value);
  @override
  Future<bool> remove(String key) => _edit((values) => values.remove(key));
  @override
  Future<bool> clear() => _edit(
    (values) => values.removeWhere((key, _) => key.startsWith('flutter.')),
  );
}
