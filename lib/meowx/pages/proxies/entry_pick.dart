import 'dart:async';

import 'package:meowx/common/common.dart';
import 'package:meowx/state.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../panel/account.dart';
import '../../panel/node_match.dart';
import '../../panel/realtime.dart';
import '../../state/meow_settings.dart';
import '../../state/realtime_sync.dart';
import '../../theme/tokens.dart';

/// 管理员自选转发链入口（规格 MeowX 仓库 Design/entry-pick.md §3）：入口气泡在记录带候选入口（管理员的连接）时变成选择列表——
/// 「跟随主控」+ 入口组每个成员（单选），选一个 = 只让这台设备的新连接固定走它（内核 `pin`），「恢复跟随主控」= 删掉固定。
/// 打开时测一次本机到各入口的延迟（内核直连 TCP，2 秒超时）并经加密 RPC 取主控测的最新「到出口」延迟。

/// 链 [chainId] 的记录（带候选的，当前订阅的主控优先）
EntryOverride? entryForChain(List<EntryOverride> entries, int chainId) {
  final list = entries.where((e) => e.chainId == chainId && e.canPick).toList();
  return list.firstWhereOrNull((e) => e.active) ?? list.firstOrNull;
}

/// 当前订阅里用到链 [chainId] 的一个节点名（回退提醒里「换一个入口」打开气泡时当标题）；找不到为 null
String? nodeNameForChain(Map<String, NodeMatchKey?> keys, List<EntryOverride> entries, int chainId) {
  final chain = entries.where((e) => e.chainId == chainId).toList();
  for (final MapEntry(:key, :value) in keys.entries) {
    if (value != null && entryOverrideFor(value.server, chain, port: value.port) != null) return key;
  }
  return null;
}

/// 气泡正文。[title] 是节点名。
class EntryPickPanel extends ConsumerStatefulWidget {
  const EntryPickPanel({super.key, required this.chainId, required this.title, this.core, this.exitFetcher});

  final int chainId;
  final String title;

  /// 测试里换掉（缺省经 [coreRealtimeProvider]）
  final CoreRealtime? core;

  /// 取主控最新的到出口延迟（缺省经加密 RPC `GET /user/forward/entry-state`，没登录时不取）；测试里换掉
  final Future<Map<String, int>> Function(int chainId)? exitFetcher;

  @override
  ConsumerState<EntryPickPanel> createState() => _EntryPickPanelState();
}

class _EntryPickPanelState extends ConsumerState<EntryPickPanel> {
  Map<String, int?> _local = const {};
  bool _measured = false;
  bool _measuring = false;
  Map<String, int> _exit = const {};
  String? _error;
  bool _busy = false;

  CoreRealtime get _core => widget.core ?? ref.read(coreRealtimeProvider);

  @override
  void initState() {
    super.initState();
    unawaited(_measure());
    unawaited(_fetchExit());
  }

  Future<void> _measure() async {
    if (_measuring) return;
    setState(() {
      _measuring = true;
      _measured = false;
    });
    Map<String, int?> local = const {};
    String? error;
    try {
      local = await _core.probe(widget.chainId);
    } catch (e) {
      error = '测本机延迟失败：$e';
    }
    if (!mounted) return;
    setState(() {
      _local = local;
      _measured = true;
      _measuring = false;
      if (error != null) _error = error;
    });
  }

  Future<void> _fetchExit() async {
    try {
      final fetch = widget.exitFetcher ?? _panelExitMs;
      final exit = await fetch(widget.chainId);
      if (mounted && exit.isNotEmpty) setState(() => _exit = exit);
    } catch (e) {
      commonPrint.log('MeowX: 取主控入口状态失败 $e');
    }
  }

  Future<Map<String, int>> _panelExitMs(int chainId) async {
    final client = ref.read(panelClientProvider);
    if (client == null) return const {};
    final token = ref.read(meowSettingProvider).account.token;
    if (token.isEmpty) return const {};
    return parseEntryStateExitMs(await client.entryState(token), chainId);
  }

  Future<void> _run(Future<String?> Function() action, String okLog) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await action();
    if (err == null) commonPrint.log('MeowX: $okLog');
    await ref.read(entryOverridesProvider.notifier).refresh(force: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  void _pin(EntryOverride entry, EntryCandidate c) {
    if (!c.healthy || entry.pinned == c.ip) return;
    unawaited(
      _run(
        () => _core.pin(widget.chainId, c.ip),
        '[Entry] chain ${widget.chainId}：固定入口 ${c.name == null ? c.ip : '${c.name}（${c.ip}）'}，只在这台设备',
      ),
    );
  }

  void _unpin(EntryOverride entry) {
    if (entry.pinned == null) return;
    final follow = entry.followingLabels.join('、');
    unawaited(_run(() => _core.unpin(widget.chainId), '[Entry] chain ${widget.chainId}：恢复跟随主控${follow.isEmpty ? '' : '（$follow）'}'));
  }

  @override
  Widget build(BuildContext context) {
    final entry = ref.watch(entryOverridesProvider.select((list) => entryForChain(list, widget.chainId)));
    final mm = context.mm;
    if (entry == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          '这条链已经没有可选的入口了',
          style: TextStyle(fontSize: MeowFont.footnote, color: mm.t2),
        ),
      );
    }
    final pinned = entry.pinnedCandidate;
    final meta = ['转发链入口', ?entry.group, if (entry.strategy != null) entryStrategyLabel(entry.strategy!)].join(' · ');
    final following = entry.followingLabels;
    final rows = <Widget>[
      _PickRow(
        selected: pinned == null,
        enabled: !_busy,
        onTap: () => _unpin(entry),
        title: Text(
          '跟随主控',
          style: TextStyle(fontSize: MeowFont.callout, fontWeight: FontWeight.w600, color: mm.t1),
        ),
        subtitle: Text(
          '主控现在用：${following.isEmpty ? '—' : following.join('、')}，换入口时自动跟上',
          style: TextStyle(fontSize: MeowFont.caption, color: mm.t2, height: 1.3),
        ),
      ),
      for (final c in entry.candidates!) _candidateRow(context, entry, c),
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(pinned == null ? Icons.alt_route_rounded : Icons.push_pin_rounded, size: 18, color: mm.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: MeowFont.headline, fontWeight: FontWeight.w700, color: mm.t1),
                ),
              ),
              const SizedBox(width: 8),
              _Chip('管理员', fg: mm.t2, bg: mm.card2),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            meta,
            style: TextStyle(fontSize: MeowFont.caption, color: mm.t2),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ColoredBox(
              color: mm.card2,
              child: Column(
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0) Divider(height: 1, thickness: 1, indent: 44, color: mm.line),
                    rows[i],
                  ],
                ],
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(fontSize: MeowFont.caption, color: mm.slow),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.info_outline_rounded, size: 14, color: mm.t2),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  pinned == null
                      ? '入口上线、卸载或故障时主控会切换，这台设备跟着换。选一个入口可以只让这台设备固定走它，方便测线路。'
                      : '只改这台设备：新连接马上走「${pinned.label}」，主控再换入口这里不跟。它被主控判定不可用时，自动回到跟随主控并提醒你。',
                  style: TextStyle(fontSize: MeowFont.caption, color: mm.t2, height: 1.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  onPressed: _measuring ? null : () => unawaited(_measure()),
                  child: Text(_measuring ? '正在测本机延迟…' : '重测本机延迟'),
                ),
              ),
              if (pinned != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.tonal(onPressed: _busy ? null : () => _unpin(entry), child: const Text('恢复跟随主控')),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _candidateRow(BuildContext context, EntryOverride entry, EntryCandidate raw) {
    final mm = context.mm;
    final c = raw.withExitMs(_exit[raw.ip] ?? raw.exitMs);
    final latency = EntryLatencyText.of(c: c, measured: _measured && !_measuring, local: _local[c.ip]);
    final color = switch (latency.tone) {
      EntryLatencyTone.good => mm.good,
      EntryLatencyTone.fair => mm.mid,
      EntryLatencyTone.bad => mm.slow,
      null => mm.t2,
    };
    return Opacity(
      opacity: c.healthy ? 1 : 0.55,
      child: _PickRow(
        selected: entry.pinned == c.ip,
        enabled: c.healthy && !_busy,
        onTap: () => _pin(entry, c),
        title: Row(
          children: [
            Flexible(
              child: Text(
                c.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: MeowFont.callout, fontWeight: FontWeight.w600, color: mm.t1),
              ),
            ),
            if (entry.ips.contains(c.ip)) ...[const SizedBox(width: 6), _Chip('主控在用', fg: mm.accent, bg: mm.soft)],
          ],
        ),
        subtitle: Text(
          c.ip,
          style: MeowFont.mono(size: MeowFont.caption2, color: mm.t2),
        ),
        trailing: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              latency.total,
              style: MeowFont.mono(size: MeowFont.footnote, weight: FontWeight.w700, color: color),
            ),
            const SizedBox(height: 2),
            Text(
              latency.detail,
              style: TextStyle(fontSize: MeowFont.caption2, color: mm.t2),
            ),
          ],
        ),
      ),
    );
  }
}

class _PickRow extends StatelessWidget {
  const _PickRow({
    required this.selected,
    required this.enabled,
    required this.onTap,
    required this.title,
    required this.subtitle,
    this.trailing,
  });

  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final Widget title;
  final Widget subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final mm = context.mm;
    return Material(
      color: selected ? mm.soft : Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: selected ? mm.accent : mm.t2,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [title, const SizedBox(height: 2), subtitle],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 8), trailing!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {required this.fg, required this.bg});

  final String text;
  final Color fg;
  final Color bg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
    child: Text(
      text,
      style: TextStyle(fontSize: MeowFont.caption2, fontWeight: FontWeight.w600, color: fg),
    ),
  );
}

/// 在屏幕中间弹出链 [chainId] 的选择列表（回退提醒里「换一个入口」用；节点格上是锚在小标下的气泡）
Future<void> showEntryPickDialog(BuildContext context, {required int chainId, required String title}) => showDialog<void>(
  context: context,
  builder: (ctx) => Dialog(
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: EntryPickPanel(chainId: chainId, title: title),
    ),
  ),
);

/// 回退提醒（规格 entry-pick §3）：「{名称} 不可用」+ 正文，按钮「知道了」「换一个入口」（打开那条链的选择列表）。
void showEntryPinReleased(EntryPinRelease release) {
  final context = globalState.navigatorKey.currentContext;
  if (context == null) return;
  unawaited(
    showDialog<void>(
      context: context,
      builder: (ctx) => EntryPinReleasedDialog(release: release),
    ),
  );
}

class EntryPinReleasedDialog extends ConsumerWidget {
  const EntryPinReleasedDialog({super.key, required this.release});

  final EntryPinRelease release;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(entryOverridesProvider);
    final canRepick = entryForChain(entries, release.chainId) != null;
    return AlertDialog(
      icon: Icon(Icons.push_pin_outlined, color: context.mm.slow),
      title: Text(release.title),
      content: Text(release.body()),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('知道了')),
        if (canRepick)
          FilledButton.tonal(
            onPressed: () {
              final nav = Navigator.of(context);
              final title = nodeNameForChain(ref.read(localNodeKeysProvider), entries, release.chainId) ?? '转发链 ${release.chainId}';
              nav.pop();
              unawaited(showEntryPickDialog(nav.context, chainId: release.chainId, title: title));
            },
            child: const Text('换一个入口'),
          ),
      ],
    );
  }
}
