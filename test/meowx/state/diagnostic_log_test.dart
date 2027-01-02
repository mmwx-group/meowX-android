import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/meowx/state/diagnostic_log.dart';
import 'package:meowx/models/models.dart';

void main() {
  String report(List<Log> logs, List<Map>? events) => utf8.decode(
    diagnosticLogReport(
      logs: logs,
      events: events,
      platform: 'windows',
      version: '0.7.0+63',
      level: LogLevel.debug,
      exportedAt: DateTime.utc(2026, 12, 9),
    ),
  );

  test(
    'exports engine timestamps, sources and local events as readable UTF-8',
    () {
      final time = DateTime.utc(2026, 12, 9, 3, 4, 5, 789);
      final log = Log.fromJson({
        'Payload': '[DNS] example.test A · hosts · RCODE 0 · 4 ms',
        'LogLevel': 'debug',
        'dateTime': time.toIso8601String(),
      });
      final output = report(
        [
          log,
          Log.app(
            '[APP] token=abc Authorization: Bearer hidden-secret '
            'https://user:pass@panel.example:8443/sub/key?code=login-secret '
            'miaomiaowu://login?code=hidden-code ss://encoded-secret',
          ),
        ],
        [
          {
            'at': time.millisecondsSinceEpoch ~/ 1000,
            'kind': '网络已切换',
            'subject': 'WLAN',
            'count': 3,
          },
        ],
      );
      expect(
        output,
        contains('${time.toLocal()} [DEBUG] [Trill] [DNS] example.test A'),
      );
      expect(output, contains('MeowX · Trill 诊断日志'));
      expect(output, contains('[INFO] [MeowX]'));
      expect(output, contains('https://panel.example:8443'));
      for (final secret in [
        'abc',
        'user:pass',
        '/sub/key',
        'login-secret',
        'encoded-secret',
        'hidden-secret',
        'hidden-code',
      ]) {
        expect(output, isNot(contains(secret)));
      }
      expect(output, contains('网络已切换 · WLAN ×3'));
      expect(output, contains('windows · 版本 0.7.0+63 · 日志等级 debug'));
    },
  );

  test('distinguishes empty event history from an unavailable core', () {
    expect(report([], []), contains('暂无事件'));
    expect(report([Log.app('[APP] 启动失败')], null), contains('启动失败'));
    expect(report([], null), contains('本机事件暂时无法读取'));
  });
}
