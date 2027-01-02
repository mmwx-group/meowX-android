import 'dart:convert';
import 'dart:typed_data';

import 'package:meowx/common/identity.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/models/models.dart';

import 'log_source.dart';

// URLs in subscription, login and transport errors can carry credentials in
// userinfo, the path, query or fragment. Keep only known network authorities.
final _url = RegExp(
  r'''\b[a-z][a-z0-9+.\-]*://[^\s<>"']+''',
  caseSensitive: false,
);
final _credentials = RegExp(
  r'''(["']?(?:authorization|proxy-authorization|access[_-]?token|refresh[_-]?token|token|password|secret|api[_-]?key)["']?\s*[:=]\s*)(?:(?:bearer|basic)\s+)?(?:"[^"\r\n]*"|'[^'\r\n]*'|[^\s,;}]+)''',
  caseSensitive: false,
);

String _safeText(String value) => value
    .replaceAllMapped(_url, (m) {
      final uri = Uri.tryParse(m[0]!);
      if (uri == null ||
          !const {
            'http',
            'https',
            'tcp',
            'udp',
            'tls',
            'quic',
          }.contains(uri.scheme) ||
          uri.host.isEmpty) {
        return '[链接已隐藏]';
      }
      final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
      final port = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://$host$port';
    })
    .replaceAllMapped(_credentials, (m) => '${m[1]}[已隐藏]');

Uint8List diagnosticLogReport({
  required List<Log> logs,
  required List<Map>? events,
  required String platform,
  required String version,
  required DateTime exportedAt,
  required LogLevel level,
}) {
  final out = StringBuffer()
    ..writeln('MeowX · ${AppIdentity.coreName} 诊断日志')
    ..writeln('平台 $platform · 版本 $version · 日志等级 ${level.name}')
    ..writeln(
      '导出时间 ${exportedAt.toIso8601String()} (${exportedAt.timeZoneName})',
    )
    ..writeln()
    ..writeln('运行日志（最近 ${logs.length} 条）');
  for (final log in logs) {
    final source = isClientLog(log) ? 'MeowX' : AppIdentity.coreName;
    out.writeln(
      '${log.dateTime} [${log.logLevel.name.toUpperCase()}] [$source] ${_safeText(logMessage(log))}',
    );
  }
  out.writeln('\n本机事件（最近 7 天）');
  if (events == null) {
    out.writeln('本机事件暂时无法读取');
  } else if (events.isEmpty) {
    out.writeln('暂无事件');
  } else {
    for (final e in events) {
      final at = e['at'];
      final time = at is int
          ? DateTime.fromMillisecondsSinceEpoch(at * 1000).toLocal().toString()
          : '';
      final detail = [
        e['kind'],
        e['subject'],
      ].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
      final count = e['count'];
      out.writeln(
        '$time ${_safeText(detail)}${count is int && count > 1 ? ' ×$count' : ''}',
      );
    }
  }
  return utf8.encode(out.toString());
}
