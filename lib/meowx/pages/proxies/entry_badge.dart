import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../panel/realtime.dart';
import '../../state/realtime_sync.dart';
import '../../theme/badges.dart';
import '../../theme/popover.dart';
import '../../theme/tokens.dart';
import 'entry_pick.dart';

/// 节点格上的「主控指定入口」小标（入口即时切换，规格 §6 的诊断显示）：这个节点的 server 现在被主控指定成某几个入口 IP 时
/// 画一个小图标，点开（桌面上悬停也行）看「主控指定入口 IP · 切换时间」（主控给了入口服务器名称时 IP 写成「名称（IP）」）。没有覆盖时什么都不画、不占位。
/// 管理员（记录带候选入口）点开是选择列表（[EntryPickPanel]，规格 MeowX 仓库 Design/entry-pick.md §3）；这台设备在这条链上固定了入口时
/// 小标换成图钉（同一条链上的节点都换）。
class EntryOverrideBadge extends ConsumerWidget {
  const EntryOverrideBadge(this.nodeName, {super.key, this.size = 14, this.fill, this.hit = 22});

  final String nodeName;
  final double size;

  /// 非 null = 节点格里带胶囊底的那颗（见 [BadgeShell]）
  final Color? fill;
  final double hit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = ref.watch(nodeEntryOverrideProvider(nodeName));
    if (entry == null) return const SizedBox.shrink();
    final mm = context.mm;
    final pinned = entry.pinnedCandidate;
    final label = pinned == null ? entryOverrideLabel(entry) : '这台设备固定入口 ${entry.ipLabelOf(pinned)}';
    return Builder(
      builder: (ctx) => Tooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => entry.canPick
              ? showAnchoredPopover(
                  ctx,
                  width: 360,
                  builder: (_) => EntryPickPanel(chainId: entry.chainId, title: nodeName),
                )
              : showAnchoredPopover(ctx, width: 260, builder: (_) => _EntryOverrideDetail(entry: entry)),
          child: BadgeShell(
            fill: fill,
            hit: hit,
            child: Icon(
              pinned == null ? Icons.alt_route_rounded : Icons.push_pin_rounded,
              size: size,
              color: mm.accent,
              semanticLabel: pinned == null ? '主控指定入口' : '已固定入口',
            ),
          ),
        ),
      ),
    );
  }
}

class _EntryOverrideDetail extends StatelessWidget {
  const _EntryOverrideDetail({required this.entry});

  final EntryOverride entry;

  @override
  Widget build(BuildContext context) {
    final mm = context.mm;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Text(
        entryOverrideLabel(entry),
        style: TextStyle(fontSize: MeowFont.footnote, color: mm.t1, height: 1.35),
      ),
    );
  }
}
