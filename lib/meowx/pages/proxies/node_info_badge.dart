import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/strings.dart';
import '../../panel/account.dart';
import '../../state/meow_settings.dart';
import '../../theme/badges.dart';
import '../../theme/popover.dart';
import '../../theme/tokens.dart';
import '../../theme/unlock_badge.dart';

/// 节点页三种小标的开关（「节点视图」里的「节点小标」，缺省全开；用户 2026-12-13，同 iOS）：
/// 节点格与组卡当前节点后面的小标都看它。只管显示，数据照常拉；喵窝小标没有开关。
typedef NodeBadgeSwitches = ({bool unlock, bool route, bool entry});

final nodeBadgeSwitchesProvider = Provider.autoDispose<NodeBadgeSwitches>(
  (ref) => ref.watch(
    meowSettingProvider.select((s) => (unlock: s.nodeBadgeUnlock, route: s.nodeBadgeRoute, entry: s.nodeBadgeEntry)),
  ),
);

/// 节点格、组卡和已打开的气泡共用同一份显示规则。回程、解锁分两次返回，气泡也要订阅后到的数据。
({NodeMedal? medal, NodeUnlocks? unlocks, bool showEntry}) watchNodeBadges(WidgetRef ref, String node) {
  final show = ref.watch(nodeBadgeSwitchesProvider);
  final medal = show.route ? ref.watch(nodeMedalsProvider.select((m) => m[node])) : null;
  final unlocks = show.unlock ? ref.watch(nodeUnlocksProvider.select((m) => m[node])) : null;
  return (medal: medal, unlocks: unlocks?.entries.isEmpty == true ? null : unlocks, showEntry: show.entry);
}

/// 信息按钮的档位：金 = 金牌回程或全部解锁，绿 = 部分解锁，灰 = 只有银牌回程 / 一个都没解锁。
enum NodeInfoTone { gold, green, gray }

/// 回程 + 解锁两者里好的那一档（用户 2026-12-13，同 iOS 的 NodeInfoBadge）。
/// 两种数据都没有 → null = 不画按钮；被「节点小标」开关关掉的那一项由调用方传 null，不参与取色。
/// 解锁记录里一条都没有的当作没有数据。
NodeInfoTone? nodeInfoTone(NodeMedal? medal, NodeUnlocks? unlocks) {
  final level = unlocks == null || unlocks.entries.isEmpty ? null : unlocks.level;
  if (medal == null && level == null) return null;
  if (medal?.medal == 'gold' || level == UnlockLevel.full) return NodeInfoTone.gold;
  if (level == UnlockLevel.partial) return NodeInfoTone.green;
  return NodeInfoTone.gray;
}

/// 色值沿用奖牌的金 / 银与解锁、延迟的绿（主题 token，深浅色各一套）。
Color nodeInfoColor(NodeInfoTone tone, MeowTokens mm) => switch (tone) {
  NodeInfoTone.gold => mm.gold,
  NodeInfoTone.green => mm.good,
  NodeInfoTone.gray => mm.silver,
};

/// 回程 + 解锁合成的信息按钮：一个星芒符号、不带字，颜色见 [nodeInfoTone]；点一下弹同一个气泡（[NodeInfoDetail]）。
/// 主控下发了才有：两种数据都没有时什么都不画、不占位。[fill] 非 null = 节点格里带胶囊底的那颗，null = 组卡当前节点后面的裸符号。
/// 主控指定入口（entry_badge.dart）与喵窝小标（mesh_badge.dart）不并进来，各是单独的一颗。
class NodeInfoBadge extends StatelessWidget {
  const NodeInfoBadge({super.key, required this.node, required this.tone, this.size = 14, this.fill, this.hit = 22});

  /// 节点格 / 组卡上写的节点名（气泡最上面写的也是它）
  final String node;
  final NodeInfoTone tone;
  final double size;
  final Color? fill;
  final double hit;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showAnchoredPopover(
        context,
        preferLargerSide: true,
        builder: (_) => NodeInfoDetail(node: node),
      ),
      child: BadgeShell(
        fill: fill,
        hit: hit,
        child: Icon(Icons.auto_awesome_rounded, size: size, color: nodeInfoColor(tone, context.mm), semanticLabel: S.nodeInfo),
      ),
    );
  }
}

/// 信息按钮的气泡：最上面节点名（只写一次），下面「回程」一段（三网回程明细）、「解锁」一段（各服务解锁情况），
/// 各段头行写小标题、不再重复节点名；只有其中一种数据时只有那一段。整张可滚动（矮屏 / 大字号时比气泡高）。
class NodeInfoDetail extends ConsumerWidget {
  const NodeInfoDetail({super.key, required this.node});

  final String node;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:medal, :unlocks, showEntry: _) = watchNodeBadges(ref, node);
    final mm = context.mm;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Text(
              node,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: MeowFont.subheadline, fontWeight: FontWeight.w700, color: mm.t1),
            ),
          ),
          if (medal != null) MedalDetail(medal: medal, sectionTitle: S.badgeRoute),
          if (medal != null && unlocks != null)
            Divider(height: 1, indent: 12, endIndent: 12, color: mm.t3.withValues(alpha: 0.2)),
          if (unlocks != null) UnlockDetail(key: ObjectKey(unlocks), node: unlocks, sectionTitle: S.badgeUnlock),
        ],
      ),
    );
  }
}
