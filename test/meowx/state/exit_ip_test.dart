import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/pages/dashboard/info_cards.dart';
import 'package:meowx/meowx/state/closed_connections.dart';
import 'package:meowx/meowx/state/connection.dart' show ConnSource;
import 'package:meowx/meowx/state/exit_ip.dart';
import 'package:meowx/meowx/state/status.dart';
import 'package:meowx/models/models.dart';
import 'package:meowx/providers/providers.dart';

class _Connections extends ConnSource {
  _Connections(this.live, this.history);
  final List<TrackerInfo> live;
  final List<ClosedConnection> history;

  @override
  Future<List<TrackerInfo>> list() async => live;
  @override
  Future<List<ClosedConnection>> closed() async => history;
}

void main() {
  test('只用本次探测的实际出口，连接已关闭时查历史，排除同域其他连接和端口复用', () async {
    const host = 'cp.cloudflare.com';
    final start = DateTime.utc(2026, 2, 3);
    final current = TrackerInfo(
      id: 'probe',
      start: start,
      metadata: const Metadata(type: 'HTTP', host: host, sourcePort: '56789'),
      chains: const ['SS-B', 'Relay-B'],
      rule: 'MATCH',
      rulePayload: '',
    );
    final other = current.copyWith(id: 'other', chains: ['SS-A']);
    final stale = other.copyWith(start: start.subtract(const Duration(seconds: 1)));
    final live = [
      other.copyWith.metadata(sourcePort: '56788'),
      other.copyWith.metadata(host: 'www.cloudflare.com'),
      other.copyWith.metadata(type: 'Tun'),
    ];
    final history = [ClosedConnection(stale, start)];
    final source = _Connections(live, history);
    Future<String?> read() => lookupExitVia(source, host, 56789, start);
    expect(await read(), isNull);
    live.add(current);
    expect(await read(), 'SS-B');
    live.removeLast();
    history.add(ClosedConnection(current, start));
    expect(await read(), 'SS-B');
  });

  test('Cloudflare trace 解析', () {
    final info = parseCloudflareTrace('fl=1\nh=cp.cloudflare.com\nip=152.175.6.247\nts=1\nloc=US\ntls=off\n');
    expect(info?.ip, '152.175.6.247');
    expect(info?.countryCode, 'US');
    expect(parseCloudflareTrace('nothing'), isNull);
  });

  test('选点立即清空旧出口，迟到的响应不能覆盖新路线，探测无路径时不沿用旧名称', () async {
    final scope = ProviderContainer(overrides: [exitIpProvider.overrideWith(_Probe.new)]);
    addTearDown(scope.dispose);
    final probe = scope.read(exitIpProvider.notifier) as _Probe;
    ExitIpState read() => scope.read(exitIpProvider);
    final initial = probe.refresh(running: true);
    probe.replies.first.complete((_a, 'A'));
    await initial;

    final old = probe.refresh(running: true);
    final finishFirst = probe.beginNodeSwitch();
    expect(read().global, isNull);
    expect(read().globalVia, isNull);
    expect(read().loadingGlobal, isTrue);
    expect(read().domestic?.ip, _direct.ip);
    expect(probe.tokens.last.isCancelled, isTrue);
    final finishLatest = probe.beginNodeSwitch();
    finishFirst();
    expect(read().switchingNode, isTrue);
    await probe.refresh(running: true);
    expect(probe.replies, hasLength(2));

    finishLatest();
    final current = probe.refresh(running: true);
    probe.replies[2].complete((_b, 'B'));
    await current;
    probe.replies[1].complete((_a, 'A'));
    await old;
    expect(read().global?.ip, _b.ip);
    expect(read().globalVia, 'B');
    final noChain = probe.refresh(running: true);
    probe.replies.last.complete((_a, null));
    await noChain;
    expect(read().global?.ip, _a.ip);
    expect(read().globalVia, isNull);
  });

  test('断开后不接收旧结果，探测失败时结束更新且不恢复上次出口', () async {
    final scope = ProviderContainer(overrides: [exitIpProvider.overrideWith(_Probe.new)]);
    addTearDown(scope.dispose);
    final probe = scope.read(exitIpProvider.notifier) as _Probe;
    ExitIpState read() => scope.read(exitIpProvider);
    final old = probe.refresh(running: true);
    probe.clearGlobal();
    probe.replies.first.complete((_a, 'A'));
    await old;
    expect(read().global, isNull);
    expect(read().globalVia, isNull);
    expect(read().loadingGlobal, isFalse);

    final finish = probe.beginNodeSwitch();
    await probe.refresh(running: false);
    finish();
    expect(read().switchingNode, isFalse);
    expect(probe.replies, hasLength(1));
    final failed = probe.refresh(running: true);
    probe.replies.last.completeError(TimeoutException('timeout'));
    await failed;
    expect(read().global, isNull);
    expect(read().loadingGlobal, isFalse);
  });

  testWidgets('首页选点当帧显示更新中，等待最后一次切换完成才自动探测，隐藏卡片不发请求', (tester) async {
    final probe = _Probe();
    final scope = ProviderContainer(
      overrides: [isRunningProvider.overrideWithValue(true), checkIpNumProvider.overrideWith(_Checks.new), exitIpProvider.overrideWith(() => probe)],
    );
    addTearDown(scope.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: const MaterialApp(home: Scaffold(body: HomeExitIp())),
      ),
    );
    await tester.pump(Duration.zero);
    probe.replies.single.complete((_a, 'SS-A'));
    await tester.pump(Duration.zero);
    expect(find.text(_a.ip), findsOneWidget);

    scope.read(checkIpNumProvider.notifier).add();
    final first = probe.beginNodeSwitch();
    await tester.pump();
    expect(find.text('更新中'), findsOneWidget);
    expect(find.text(_a.ip), findsNothing);
    expect(find.textContaining('SS-A'), findsNothing);
    expect(find.text(_direct.ip), findsOneWidget);
    final last = probe.beginNodeSwitch();
    first();
    scope.read(checkIpNumProvider.notifier).add();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('更新中'), findsOneWidget);
    expect(probe.replies, hasLength(1));
    last();
    await tester.pump(Duration.zero);
    expect(probe.replies, hasLength(2));
    probe.replies.last.complete((_b, 'Relay-B'));
    await tester.pump(Duration.zero);
    expect(find.text(_b.ip), findsOneWidget);
    expect(find.textContaining('Relay-B'), findsOneWidget);
    expect(find.text('更新中'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(probe.replies, hasLength(2));
    final finish = probe.beginNodeSwitch();
    await tester.pumpWidget(const SizedBox.shrink());
    finish();
    await tester.pump();
    expect(probe.replies, hasLength(2));
  });
}

final _a = IpInfo(ip: '192.0.2.1', countryCode: 'HK');
final _b = IpInfo(ip: '2001:db8::1', countryCode: 'US');
final _direct = IpInfo(ip: '203.0.113.42', countryCode: 'CN');

class _Probe extends ExitIpController {
  final replies = <Completer<(IpInfo, String?)?>>[];
  final tokens = <CancelToken>[];

  @override
  Future<IpInfo?> queryDomestic(CancelToken token) async => _direct;

  @override
  Future<(IpInfo, String?)?> queryGlobal(CancelToken token) {
    tokens.add(token);
    final reply = Completer<(IpInfo, String?)?>();
    replies.add(reply);
    return reply.future;
  }
}

class _Checks extends CheckIpNum {
  @override
  int build() => 0;

  @override
  void onUpdate(int value) {}
}
