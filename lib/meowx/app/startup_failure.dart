import 'dart:io';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

/// 初始化首帧之前还没有主界面的 Navigator、偏好或翻译资源。
class StartupFailure extends StatefulWidget {
  const StartupFailure({super.key, required this.message, required this.retry});

  final String message;
  final Future<void> Function() retry;

  @override
  State<StartupFailure> createState() => _StartupFailureState();
}

class _StartupFailureState extends State<StartupFailure> {
  bool _busy = false;

  Future<void> _retry() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.retry();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('MeowX 启动失败', style: TextStyle(fontSize: 22)),
                const SizedBox(height: 12),
                Text(widget.message, textAlign: TextAlign.center),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _busy ? null : _retry,
                  child: Text(_busy ? '正在重试…' : '重试'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> showStartupFailure(
  String message,
  Future<void> Function() retry,
) async {
  runApp(StartupFailure(message: message, retry: retry));
  if (!Platform.isWindows) return;
  // Windows runner 创建的是隐藏窗口，此处还不能调用依赖 AppController 的 Window.show。
  await windowManager.ensureInitialized();
  await windowManager.setPreventClose(false);
  await windowManager.setTitleBarStyle(TitleBarStyle.normal);
  await windowManager.center();
  await windowManager.show();
  await windowManager.focus();
}
