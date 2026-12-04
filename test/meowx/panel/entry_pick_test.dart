import 'dart:convert';

import 'package:meowx/meowx/panel/realtime.dart';
import 'package:flutter_test/flutter_test.dart';

// 管理员自选转发链入口（规格 MeowX 仓库 Design/entry-pick.md）在 Dart 一侧的调用与解析：
// 内核 meowRealtime 的 pin / unpin / probe、entries 回包里的候选与固定、主控 entry-state 里的到出口延迟、回退事件的文字。

const _record = {
  'server': 'hk-entry.example.com',
  'chainId': 7,
  'ips': ['203.0.113.11'],
  'rev': 1794000123456,
  'ports': [50520],
  'names': {'203.0.113.11': '香港入口 A'},
  'group': '香港入口组',
  'strategy': 'lowest_latency',
  'active': true,
  'candidates': [
    {'ip': '203.0.113.11', 'name': '香港入口 A', 'healthy': true, 'exitMs': 38},
    {'ip': '203.0.113.12', 'name': '香港入口 B', 'healthy': true, 'exitMs': 52},
    {'ip': '198.51.100.7', 'name': '深圳入口 C', 'healthy': true, 'exitMs': 31},
    {'ip': '198.51.100.9', 'name': '广州入口 D', 'healthy': false},
  ],
};

void main() {
  group('CoreRealtime 自选入口', () {
    late List<Map<String, Object?>> sent;
    late String reply;
    late CoreRealtime core;

    setUp(() {
      sent = [];
      reply = '{}';
      core = CoreRealtime((p) async {
        sent.add(json.decode(json.encode(p)) as Map<String, Object?>);
        return reply;
      });
    });

    test('pin / unpin 的参数；内核拒绝时回错误文字', () async {
      expect(await core.pin(7, '198.51.100.7'), isNull);
      expect(sent.last, {'op': 'pin', 'chainId': 7, 'ip': '198.51.100.7'});
      reply = '{"error":"这个入口主控判定不可用"}';
      expect(await core.pin(7, '198.51.100.9'), '这个入口主控判定不可用');
      reply = '{"removed":1}';
      expect(await core.unpin(7), isNull);
      expect(sent.last, {'op': 'unpin', 'chainId': 7});
    });

    test('IPv6 候选：照样能固定、能测、能解析；IPv6 关着时内核的拒绝原样回', () async {
      expect(await core.pin(7, '2001:db8::11'), isNull);
      expect(sent.last, {'op': 'pin', 'chainId': 7, 'ip': '2001:db8::11'});
      reply = '{"error":"IPv6 已关闭，不能固定 IPv6 入口"}';
      expect(await core.pin(7, '2001:db8::12'), 'IPv6 已关闭，不能固定 IPv6 入口');
      reply = '{"results":[{"ip":"2001:db8::11","ms":9},{"ip":"203.0.113.11","ms":14}]}';
      expect(await core.probe(7), {'2001:db8::11': 9, '203.0.113.11': 14});
      final e = EntryOverride.fromJson({
        ..._record,
        'ips': ['2001:db8::11'],
        'pinned': '2001:db8::11',
        'candidates': [
          {'ip': '2001:db8::11', 'name': '香港入口 A6', 'healthy': true, 'exitMs': 40},
          {'ip': '203.0.113.11', 'healthy': true},
        ],
      });
      expect(e.pinnedCandidate?.label, '香港入口 A6');
      expect(e.followingLabels, ['香港入口 A6']);
      expect(entryOverrideFor('hk-entry.example.com', [e], port: 50520), e);
    });

    test('probe：IP → 毫秒，缺 ms 的是超时；内核报错抛出', () async {
      reply = '{"results":[{"ip":"203.0.113.11","ms":14},{"ip":"198.51.100.7"}]}';
      expect(await core.probe(7), {'203.0.113.11': 14, '198.51.100.7': null});
      expect(sent.last, {'op': 'probe', 'chainId': 7});
      reply = '{"error":"这条链没有可选的入口"}';
      expect(() => core.probe(7), throwsA(isA<EntryProbeException>()));
    });

    test('entries 回包里的候选、组、策略与固定', () async {
      reply = json.encode({
        'entries': [
          {..._record, 'pinned': '198.51.100.7', 'pinnedAt': 1},
          {
            'server': 'plain.example.com',
            'chainId': 9,
            'ips': ['192.0.2.1', '192.0.2.2'],
            'active': true,
          },
        ],
      });
      final list = await core.entries();
      final hk = list.first;
      expect(hk.canPick, isTrue);
      expect(hk.candidates!.map((c) => c.label), ['香港入口 A', '香港入口 B', '深圳入口 C', '广州入口 D']);
      expect(hk.candidates![3].healthy, isFalse);
      expect(hk.candidates![3].exitMs, isNull);
      expect((hk.group, hk.strategy, hk.pinned), ('香港入口组', 'lowest_latency', '198.51.100.7'));
      expect(hk.pinnedCandidate?.name, '深圳入口 C');
      expect(hk.followingLabels, ['香港入口 A']);
      // 普通用户：没有候选、不能选
      final plain = list.last;
      expect((plain.canPick, plain.candidates, plain.pinned), (false, null, null));
      // 候选的健康变了（同 rev 的补字段）也要算不同，界面才会跟着换
      final unhealthy = EntryOverride.fromJson({
        ..._record,
        'candidates': [
          for (final c in _record['candidates'] as List) {...c as Map<String, Object?>, 'healthy': false},
        ],
      });
      expect(unhealthy == EntryOverride.fromJson(_record), isFalse);
      expect(EntryOverride.fromJson(_record) == EntryOverride.fromJson(_record), isTrue);
    });
  });

  test('策略中文', () {
    expect(
      ['round_robin', 'lowest_latency', 'priority', 'least_conn', 'weighted', 'percentage', 'cycle', 'custom_x'].map(entryStrategyLabel),
      ['轮询', '最低延迟优先', '主备', '最少连接', '加权', '按剩余流量', '按周期', 'custom_x'],
    );
  });

  test('主控 entry-state：只取这条链候选的 exitMs', () {
    final body = {
      'ready': true,
      'entries': [
        {
          ..._record,
          'candidates': [
            {'ip': '203.0.113.11', 'healthy': true, 'exitMs': 40},
            {'ip': '198.51.100.9', 'healthy': false},
          ],
        },
        {
          'server': 'other',
          'chainId': 8,
          'candidates': [
            {'ip': '192.0.2.1', 'healthy': true, 'exitMs': 5},
          ],
        },
      ],
    };
    expect(parseEntryStateExitMs(body, 7), {'203.0.113.11': 40});
    expect(parseEntryStateExitMs({'ready': true, 'entries': []}, 7), isEmpty);
    expect(parseEntryStateExitMs(null, 7), isEmpty);
  });

  test('延迟两行与颜色档：< 80 绿、80–200 橙、> 200 / 超时红', () {
    const a = EntryCandidate(ip: '203.0.113.11', healthy: true, exitMs: 38);
    final good = EntryLatencyText.of(c: a, measured: true, local: 14);
    expect((good.total, good.detail, good.tone), ('52 ms', '本机 14 + 到出口 38', EntryLatencyTone.good));
    expect(EntryLatencyText.of(c: a, measured: true, local: 100).tone, EntryLatencyTone.fair);
    expect(EntryLatencyText.of(c: a, measured: true, local: 162).tone, EntryLatencyTone.fair);
    expect(EntryLatencyText.of(c: a, measured: true, local: 163).tone, EntryLatencyTone.bad);
    final timeout = EntryLatencyText.of(c: a, measured: true);
    expect((timeout.total, timeout.tone), ('超时', EntryLatencyTone.bad));
    const noExit = EntryCandidate(ip: '203.0.113.12', healthy: true);
    expect(EntryLatencyText.of(c: noExit, measured: true, local: 20).detail, '本机 20 · 到出口未知');
    expect(EntryLatencyText.of(c: noExit, measured: true, local: 20).total, '20 ms');
    final pending = EntryLatencyText.of(c: a, measured: false);
    expect((pending.total, pending.tone), ('…', null));
    final bad = EntryLatencyText.of(c: const EntryCandidate(ip: '198.51.100.9'), measured: true, local: 5);
    expect((bad.total, bad.detail, bad.tone), ('异常', '主控判定不可用', EntryLatencyTone.bad));
  });

  test('回退事件：标题、正文、日志', () {
    final at = DateTime(2026, 12, 4, 9, 5);
    final r = EntryPinRelease.fromCoreEvent({
      'panel': 'https://panel.example.com',
      'chainId': 7,
      'ip': '198.51.100.7',
      'name': '深圳入口 C',
      'reason': 'unhealthy',
      'follow': ['香港入口 A（203.0.113.11）', '203.0.113.12'],
      'at': at.millisecondsSinceEpoch,
    })!;
    expect(r.title, '深圳入口 C 不可用');
    expect(r.body(), '主控 09:05 判定它不通。这台设备已回到跟随主控，现在走香港入口 A、203.0.113.12。它恢复后不会自动再固定回去。');
    expect(r.logLine, '[Entry] chain 7：固定的入口 深圳入口 C（198.51.100.7） 不可用（主控判定异常），回到跟随主控（香港入口 A（203.0.113.11）、203.0.113.12）');
    final removed = EntryPinRelease.fromCoreEvent({'chainId': 7, 'ip': '198.51.100.7', 'reason': 'removed'})!;
    expect((removed.title, removed.reasonText), ('198.51.100.7 不可用', '已移出入口组'));
    expect(EntryPinRelease.fromCoreEvent({'chainId': 0, 'ip': 'x'}), isNull);
    expect(EntryPinRelease.fromCoreEvent('nope'), isNull);
  });
}
