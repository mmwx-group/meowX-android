import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/state/status.dart';
import 'package:meowx/meowx/theme/badges.dart';
import 'package:meowx/meowx/theme/tokens.dart';

void main() {
  test('配置和内核返回的 Xwan 都显示 TLS 与同一协议徽标', () {
    for (final type in ['xwan', 'Xwan', ' XWAN ']) {
      final container = ProviderContainer(
        overrides: [
          currentRawConfigProvider.overrideWithValue({
            'proxies': [
              {'name': 'a', 'type': type},
              {'name': 'b', 'type': 'http'},
            ],
          }),
        ],
      );
      addTearDown(container.dispose);
      final meta = container.read(proxyMetaProvider);
      expect(meta['a']?.securitySubtitle, 'tls');
      expect(meta['b']?.tls, isFalse);
      for (final tokens in [MeowTokens.light, MeowTokens.dark]) {
        final badge = protoStyle(type, tokens);
        expect(badge.label, 'xwan');
        expect(badge.color, isNot(tokens.t2));
      }
    }
  });
}
