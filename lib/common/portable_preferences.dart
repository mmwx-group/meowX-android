import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:synchronized/synchronized.dart';

/// The Windows plugin normally stores preferences beside the installed app's
/// roaming profile. A portable runner keeps the Flutter preferences with its data.
void configurePortablePreferences() {
  if (!Platform.isWindows) return;
  final appDir = path.dirname(Platform.resolvedExecutable);
  if (File(path.join(appDir, 'portable')).existsSync()) {
    SharedPreferencesStorePlatform.instance =
        _PortablePreferences(File(path.join(appDir, 'data', 'preferences.json')));
  }
}

class _PortablePreferences extends SharedPreferencesStorePlatform {
  _PortablePreferences(this.file);
  final File file;
  final _queue = Lock();

  Future<Map<String, Object>> _read() async {
    if (!await file.exists()) return {};
    final raw = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return {for (final e in raw.entries) if (e.value != null)
      e.key: e.value is List ? List<String>.from(e.value as List) : e.value as Object};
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
  Future<Map<String, Object>> getAll() => _queue.synchronized(_read);
  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      _edit((values) => values[key] = value);
  @override
  Future<bool> remove(String key) => _edit((values) => values.remove(key));
  @override
  Future<bool> clear() => _edit((values) => values.removeWhere((key, _) => key.startsWith('flutter.')));
}
