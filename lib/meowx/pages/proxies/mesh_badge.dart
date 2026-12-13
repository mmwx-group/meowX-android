import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/mesh.dart';
import '../../state/mesh_paths.dart';
import '../../state/meow_settings.dart';
import '../../state/status.dart';
import '../../theme/badges.dart';
import '../../theme/m3.dart';
import '../../theme/meow_dialog.dart';
import '../../theme/mesh_glyph.dart';
import '../../theme/tokens.dart';

/// 节点格上的「喵窝」小标（喵窝白名单直连，规格 B4）：订阅里的白名单节点（`_mmwx-mesh`）这次经喵窝拨号时画喵窝图标，
/// 点开是链路气泡（到哪台服务器、现在走直连 / 经哪台设备中继 / 经哪台中继服务器，见 [MeshViaDetail]）。
/// 不是这种节点时什么都不画、不占位。
class MeshViaBadge extends ConsumerWidget {
  const MeshViaBadge(this.nodeName, {super.key, this.size = 14, this.fill, this.hit = 22});

  final String nodeName;
  final double size;

  /// 非 null = 节点格里带胶囊底的那颗（见 [BadgeShell]）
  final Color? fill;
  final double hit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final via = ref.watch(meshWhitelistNodesProvider.select((s) => s.contains(nodeName)));
    if (!via) return const SizedBox.shrink();
    final mm = context.mm;
    return Builder(
      builder: (ctx) => Tooltip(
        message: '经喵窝连接',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => showMeowPopover<void>(ctx, title: nodeName, width: 300, builder: (_) => MeshViaDetail(nodeName: nodeName)),
          child: BadgeShell(fill: fill, hit: hit, child: MeshGlyph(size: size, color: mm.accent)),
        ),
      ),
    );
  }
}

/// 链路气泡（与 MeowX 的 MeshViaDetail 同一套）：「连到 服务器名 喵窝 IP」→ 带底色的一块：图标 + 大字一句
/// （直连绿色、设备中继强调色）+ 等宽小字（地址 / 时延）+ 本机说不清时主控的记录 → 底部说明。
/// 打开时问一次内核状态、拉一次主控汇总的路径。
class MeshViaDetail extends ConsumerStatefulWidget {
  const MeshViaDetail({super.key, required this.nodeName});

  final String nodeName;

  @override
  ConsumerState<MeshViaDetail> createState() => _MeshViaDetailState();
}

class _MeshViaDetailState extends ConsumerState<MeshViaDetail> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      final c = ref.read(meshProvider.notifier);
      unawaited(c.pollEngine());
      unawaited(c.pollPaths(every: Duration.zero));
    });
  }

  @override
  Widget build(BuildContext context) {
    final mm = context.mm;
    final state = ref.watch(meshProvider);
    final mesh = ref.watch(meowSettingProvider.select((s) => s.mesh));
    final self = state.selfDevice(mesh.nodeId);
    final ip = meshRuntime.whitelistServers[widget.nodeName];
    final info = meshViaInfo(
      serverIp: ip,
      meshOn: mesh.enabled && ref.watch(isRunningProvider),
      engine: state.engine,
      paths: state.paths,
      servers: state.servers,
      selfId: self?.id,
      selfIp: state.selfAddress(mesh.nodeId),
    );
    final color = switch (info.kind) {
      MeshViaKind.direct => mm.good,
      MeshViaKind.relay => mm.accent,
      MeshViaKind.derp || MeshViaKind.idle => mm.t1,
      MeshViaKind.unavailable => mm.slow,
    };
    final icon = switch (info.kind) {
      MeshViaKind.direct => Icons.swap_horiz_rounded,
      MeshViaKind.relay => Icons.hub_outlined,
      MeshViaKind.derp => Icons.dns_outlined,
      MeshViaKind.idle => Icons.bedtime_outlined,
      MeshViaKind.unavailable => Icons.warning_amber_rounded,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '连到 ', style: TextStyle(fontSize: MeowFont.caption, color: mm.t2)),
              TextSpan(text: info.target, style: TextStyle(fontSize: MeowFont.footnote, fontWeight: FontWeight.w600, color: mm.t1)),
              if (info.ip case final ip? when ip != info.target)
                TextSpan(text: '  $ip', style: MeowFont.mono(size: MeowFont.caption, color: mm.t2)),
            ],
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(info.path, style: TextStyle(fontSize: MeowFont.subheadline, fontWeight: FontWeight.w600, color: color)),
                    for (final line in info.details) ...[
                      const SizedBox(height: 3),
                      SelectableText(line, style: MeowFont.mono(size: MeowFont.caption, color: mm.t2)),
                    ],
                    if (info.panel case final panel?) ...[
                      const SizedBox(height: 3),
                      Text(panel, style: TextStyle(fontSize: MeowFont.caption, color: mm.t2)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '白名单服务器节点走喵窝，不占服务器的 IP 白名单名额',
          style: TextStyle(fontSize: MeowFont.caption, color: context.cs.onSurfaceVariant, height: 1.45),
        ),
      ],
    );
  }
}
