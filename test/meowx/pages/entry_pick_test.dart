import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/pages/proxies/entry_badge.dart';
import 'package:meowx/meowx/pages/proxies/entry_pick.dart';
import 'package:meowx/meowx/panel/account.dart';
import 'package:meowx/meowx/panel/node_match.dart';
import 'package:meowx/meowx/panel/realtime.dart';
import 'package:meowx/meowx/state/entry_pin_notices.dart';
import 'package:meowx/meowx/state/realtime_sync.dart';

// 管理员自选转发链入口（规格 MeowX 仓库 Design/entry-pick.md §3）的界面：
// 没有候选时气泡与以前一样；有候选时是选择列表、可固定 / 恢复；固定后小标换图钉；回退提醒。

const _node = '🇭🇰 香港 IEPL 01';

/// 假内核：按 op 回包，记下固定
class _FakeCore {
  _FakeCore({required this.admin});

  final bool admin;
  String? pinned;
  final sent = <Map<String, Object?>>[];

  Map<String, Object?> get record => {
    'server': 'hk-entry.example.com',
    'chainId': 7,
    'ips': ['203.0.113.11', '203.0.113.12'],
    'rev': 100,
    'ports': [50520],
    'active': true,
    if (admin) ...{
      'group': '香港入口组',
      'strategy': 'lowest_latency',
      'candidates': [
        {'ip': '203.0.113.11', 'name': '香港入口 A', 'healthy': true, 'exitMs': 38},
        {'ip': '203.0.113.12', 'name': '香港入口 B', 'healthy': true, 'exitMs': 52},
        {'ip': '198.51.100.7', 'name': '深圳入口 C', 'healthy': true, 'exitMs': 31},
        {'ip': '198.51.100.9', 'name': '广州入口 D', 'healthy': false},
      ],
    },
    'pinned': ?pinned,
  };

  Future<String> send(Map<String, Object?> p) async {
    sent.add(p);
    switch (p['op']) {
      case 'entries':
        return json.encode({
          'entries': [record],
        });
      case 'pin':
        pinned = p['ip'] as String;
        return '{}';
      case 'unpin':
        pinned = null;
        return '{"removed":1}';
      case 'probe':
        return json.encode({
          'results': [
            {'ip': '203.0.113.11', 'ms': 14},
            {'ip': '203.0.113.12', 'ms': 21},
            {'ip': '198.51.100.7'},
          ],
        });
    }
    return '{}';
  }
}

class _Entries extends EntryOverridesController {
  _Entries(this.core);

  final CoreRealtime core;

  @override
  List<EntryOverride> build() {
    Future.microtask(() => refresh(force: true));
    return const [];
  }

  @override
  Future<void> refresh({bool force = false}) async => state = await core.entries();
}

Future<_FakeCore> _pump(WidgetTester tester, {required bool admin}) async {
  final fake = _FakeCore(admin: admin);
  final core = CoreRealtime(fake.send);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        coreRealtimeProvider.overrideWithValue(core),
        entryOverridesProvider.overrideWith(() => _Entries(core)),
        panelClientProvider.overrideWithValue(null),
        localNodeKeysProvider.overrideWithValue({
          _node: NodeMatchKey.of(type: 'vless', server: 'hk-entry.example.com', port: 50520),
          '同链另一个节点': NodeMatchKey.of(type: 'vless', server: 'hk-entry.example.com', port: 50520),
        }),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                EntryOverrideBadge(_node, key: const Key('a')),
                EntryOverrideBadge('同链另一个节点', key: const Key('b')),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fake;
}

void main() {
  testWidgets('普通用户（没有候选）：气泡与以前一样，只有「主控指定入口」一行', (tester) async {
    await _pump(tester, admin: false);
    expect(find.byIcon(Icons.alt_route_rounded), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('a')));
    await tester.pumpAndSettle();
    expect(find.textContaining('主控指定入口 203.0.113.11, 203.0.113.12'), findsWidgets);
    expect(find.text('跟随主控'), findsNothing);
    expect(find.text('管理员'), findsNothing);
  });

  testWidgets('管理员：选择列表、本机延迟、固定后同链节点都换图钉、恢复跟随主控', (tester) async {
    tester.view.physicalSize = const Size(1200, 2000);
    addTearDown(tester.view.reset);
    final fake = await _pump(tester, admin: true);
    await tester.tap(find.byKey(const Key('a')));
    await tester.pumpAndSettle();
    expect(find.text('管理员'), findsOneWidget);
    expect(find.text('转发链入口 · 香港入口组 · 最低延迟优先'), findsOneWidget);
    expect(find.text('跟随主控'), findsOneWidget);
    expect(find.text('主控现在用：香港入口 A、香港入口 B，换入口时自动跟上'), findsOneWidget);
    expect(find.text('主控在用'), findsNWidgets(2));
    expect(fake.sent.where((p) => p['op'] == 'probe').single, {'op': 'probe', 'chainId': 7});
    // 本机 + 到出口
    expect(find.text('52 ms'), findsOneWidget);
    expect(find.text('本机 14 + 到出口 38'), findsOneWidget);
    expect(find.text('本机 超时 + 到出口 31'), findsOneWidget);
    expect(find.text('异常'), findsOneWidget);
    expect(find.text('主控判定不可用'), findsOneWidget);
    expect(find.textContaining('选一个入口可以只让这台设备固定走它'), findsOneWidget);
    expect(find.text('恢复跟随主控'), findsNothing);

    // 不可用的点不动
    await tester.ensureVisible(find.text('广州入口 D'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('广州入口 D'));
    await tester.pumpAndSettle();
    expect(fake.sent.where((p) => p['op'] == 'pin'), isEmpty);

    await tester.ensureVisible(find.text('深圳入口 C'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深圳入口 C'));
    await tester.pumpAndSettle();
    expect(fake.sent.where((p) => p['op'] == 'pin').single, {'op': 'pin', 'chainId': 7, 'ip': '198.51.100.7'});
    expect(find.textContaining('新连接马上走「深圳入口 C」'), findsOneWidget);
    expect(find.text('恢复跟随主控'), findsOneWidget);
    // 同一条链上的两个节点小标都换成图钉
    expect(find.byIcon(Icons.push_pin_rounded), findsNWidgets(3)); // 两个小标 + 气泡标题
    await tester.ensureVisible(find.text('恢复跟随主控'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复跟随主控'));
    await tester.pumpAndSettle();
    expect(fake.sent.last['op'], 'entries');
    expect(fake.sent.where((p) => p['op'] == 'unpin').single, {'op': 'unpin', 'chainId': 7});
    expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
    expect(find.textContaining('选一个入口可以只让这台设备固定走它'), findsOneWidget);
  });

  testWidgets('打开时取主控最新的到出口延迟', (tester) async {
    final fake = _FakeCore(admin: true);
    final core = CoreRealtime(fake.send);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [coreRealtimeProvider.overrideWithValue(core), entryOverridesProvider.overrideWith(() => _Entries(core))],
        child: MaterialApp(
          home: Scaffold(
            body: EntryPickPanel(chainId: 7, title: _node, core: core, exitFetcher: (_) async => {'203.0.113.11': 100}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('本机 14 + 到出口 100'), findsOneWidget);
    expect(find.text('114 ms'), findsOneWidget);
  });

  testWidgets('回退提醒：标题、正文、「知道了」「换一个入口」', (tester) async {
    final fake = _FakeCore(admin: true);
    final core = CoreRealtime(fake.send);
    final shown = <EntryPinRelease>[];
    final logs = <String>[];
    late EntryPinNotices notices;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreRealtimeProvider.overrideWithValue(core),
          entryOverridesProvider.overrideWith(() => _Entries(core)),
          localNodeKeysProvider.overrideWithValue({_node: NodeMatchKey.of(type: 'vless', server: 'hk-entry.example.com', port: 50520)}),
          entryPinNoticesProvider.overrideWith((ref) {
            final n = EntryPinNotices(ref, messages: const Stream.empty(), show: shown.add, foreground: () => true, log: logs.add);
            return n;
          }),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              notices = ref.read(entryPinNoticesProvider);
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    notices.handle({
      'chainId': 7,
      'ip': '198.51.100.7',
      'name': '深圳入口 C',
      'reason': 'unhealthy',
      'follow': ['香港入口 A（203.0.113.11）'],
      'at': DateTime(2026, 12, 4, 21, 30).millisecondsSinceEpoch,
    });
    notices.handle({'chainId': 0});
    expect(shown.single.title, '深圳入口 C 不可用');
    expect(logs.single, contains('[Entry] chain 7：固定的入口 深圳入口 C（198.51.100.7） 不可用（主控判定异常）'));

    // 提醒的样子与「换一个入口」
    final context = tester.element(find.byType(Scaffold));
    showDialog<void>(
      context: context,
      builder: (_) => EntryPinReleasedDialog(release: shown.single),
    );
    await tester.pumpAndSettle();
    expect(find.text('深圳入口 C 不可用'), findsOneWidget);
    expect(find.text('主控 21:30 判定它不通。这台设备已回到跟随主控，现在走香港入口 A。它恢复后不会自动再固定回去。'), findsOneWidget);
    expect(find.text('知道了'), findsOneWidget);
    await tester.tap(find.text('换一个入口'));
    await tester.pumpAndSettle();
    expect(find.text('跟随主控'), findsOneWidget);
    expect(find.text(_node), findsOneWidget);
  });
}
