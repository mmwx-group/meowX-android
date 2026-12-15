import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/panel/account.dart';
import 'package:meowx/meowx/panel/client.dart';
import 'package:meowx/meowx/state/meow_settings.dart';
import 'package:meowx/models/models.dart';

const _host = 'https://panel.example.com';

class _Settings extends MeowSetting {
  @override
  MeowSettings build() => const MeowSettings(
    account: MeowAccount(host: _host, token: 'test'),
  );
}

class _Panel extends PanelClient {
  _Panel() : super(_host);

  bool enabled = true;
  int requests = 0;
  FutureOr<Map<String, dynamic>> response = {
    'success': true,
    'nodes': [
      {
        'name': '香港',
        'unlocks': [
          {'service': 'netflix', 'status': 'yes'},
        ],
      },
    ],
  };

  @override
  Future<Map<String, dynamic>> rpc(
    String path, {
    String method = 'POST',
    Map<String, dynamic> payload = const {},
    String? token,
  }) async {
    switch (path) {
      case '/user/features':
        return {'success': true, 'unlock_check': enabled, 'return_routes': true};
      case '/user/return-routes':
        return {
          'success': true,
          'nodes': [
            {'name': '香港', 'medal': 'gold', 'routes': []},
          ],
        };
      case '/user/unlocks':
        requests++;
        return response;
      default:
        throw StateError(path);
    }
  }
}

void main() {
  late ProviderContainer container;
  late _Panel panel;
  late AccountActions actions;

  setUp(() {
    panel = _Panel();
    container = ProviderContainer(
      overrides: [meowSettingProvider.overrideWith(_Settings.new), panelClientProvider.overrideWithValue(panel)],
    );
    addTearDown(container.dispose);
    actions = container.read(accountActionsProvider);
  });

  test('首次只拿到回程，切回节点页就能补齐解锁，无需重新登录', () async {
    final valid = panel.response;
    panel.response = {'success': false};
    await actions.refreshExtras();
    expect(container.read(nodeMedalsProvider)['香港']?.medal, 'gold');
    expect(container.read(nodeUnlocksProvider), isEmpty);

    panel.response = valid;
    await actions.refreshExtras(ifStale: true);
    expect(container.read(nodeUnlocksProvider)['香港']?.entries.single.service, 'netflix');
  });

  test('回程成功、解锁出错时保留上次解锁结果，重进节点页补拉，成功后恢复节流', () async {
    await actions.refreshExtras();
    final previous = container.read(nodeUnlocksProvider)['香港'];
    expect(previous?.entries.single.service, 'netflix');

    panel.response = {'success': false, 'error': 'temporary failure'};
    await actions.refreshExtras();
    expect(container.read(nodeMedalsProvider)['香港']?.medal, 'gold');
    expect(container.read(nodeUnlocksProvider)['香港'], same(previous));

    panel.response = {'success': true, 'nodes': []};
    await actions.refreshExtras(ifStale: true);
    expect(panel.requests, 3);
    expect(container.read(nodeUnlocksProvider), isEmpty);
    await actions.refreshExtras(ifStale: true);
    expect(panel.requests, 3);
  });

  test('主控关闭解锁时清空旧结果，仍展示回程，不再请求解锁', () async {
    await actions.refreshExtras();
    panel.enabled = false;
    await actions.refreshExtras();
    expect(panel.requests, 1);
    expect(container.read(nodeUnlocksProvider), isEmpty);
    expect(container.read(nodeMedalsProvider)['香港']?.medal, 'gold');
  });

  test('上一轮的解锁结果晚到，不覆盖新一轮的结果', () async {
    final valid = panel.response;
    final pending = Completer<Map<String, dynamic>>();
    panel.response = pending.future;
    final first = actions.refreshExtras();
    await Future<void>.delayed(Duration.zero);
    expect(panel.requests, 1);
    panel.response = valid;
    await actions.refreshExtras();
    pending.complete({'success': true, 'nodes': []});
    await first;
    expect(container.read(nodeUnlocksProvider)['香港']?.entries.single.service, 'netflix');
  });
}
