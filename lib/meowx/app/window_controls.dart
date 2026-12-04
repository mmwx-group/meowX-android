import 'dart:io' show Platform;

import 'package:meowx/common/common.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../theme/tokens.dart';

/// Linux 构建机上的 widget 测试默认使用移动布局。
final hasDesktopWindowControls = system.isWindows || (system.isLinux && !Platform.environment.containsKey('FLUTTER_TEST'));

const previewDesktop = bool.fromEnvironment('MEOWX_PREVIEW_DESKTOP');

/// 按住拖动窗口（Windows / Linux）；别的平台原样返回。只接拖动、不接双击：祖先上挂双击会让里面按钮的单击要等双击超时才触发。
class WindowDragArea extends StatelessWidget {
  const WindowDragArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!hasDesktopWindowControls) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      child: child,
    );
  }
}

/// 窗口栏在 Navigator 的滚动和点击区域之外；主页、弹窗与二级页共用这一行。
class DesktopWindowFrame extends StatelessWidget {
  const DesktopWindowFrame({super.key, required this.controls, required this.child});

  final Widget controls;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 40,
              child: Row(
                children: [
                  const Expanded(child: WindowDragArea(child: SizedBox.expand())),
                  controls,
                  const SizedBox(width: 4),
                ],
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// Android 模拟器预览桌面布局时使用与桌面相同的窗口栏尺寸。
class PreviewWindowControls extends StatelessWidget {
  const PreviewWindowControls({super.key});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final icon in [Icons.push_pin_outlined, Icons.remove, Icons.crop_square, Icons.close])
          SizedBox(width: 40, child: Icon(icon, size: 20, color: context.mm.t1)),
      ],
    );
  }
}
