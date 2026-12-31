import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/models/models.dart';

void main() {
  test('旧配置默认关闭 TProxy，单独修改透明端口能触发运行中更新', () {
    const initial = UpdateParams(
      tun: Tun(),
      mixedPort: 7890,
      allowLan: false,
      findProcessMode: FindProcessMode.off,
      mode: Mode.rule,
      logLevel: LogLevel.warning,
      ipv6: true,
      tcpConcurrent: true,
      externalController: ExternalControllerStatus.close,
      unifiedDelay: true,
    );
    final legacy = jsonDecode(jsonEncode(initial)) as Map<String, dynamic>;
    legacy.remove('tproxy-port');
    expect(UpdateParams.fromJson(legacy).tproxyPort, 0);
    final enabled = initial.copyWith(tproxyPort: 9888);
    expect(enabled, isNot(initial));
    final data = jsonDecode(jsonEncode(enabled)) as Map<String, dynamic>;
    expect(data['mixed-port'], 7890);
    expect(data['tproxy-port'], 9888);
    expect(UpdateParams.fromJson(data), enabled);
    expect(enabled.copyWith(tproxyPort: 0), initial);
  });
}
