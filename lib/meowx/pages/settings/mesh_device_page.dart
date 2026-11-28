import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meowx/state.dart';

import '../../state/format.dart';
import '../../state/mesh.dart';
import '../../state/mesh_paths.dart';
import '../../state/meow_settings.dart';
import '../../theme/tokens.dart';
import '../me/me_kit.dart';

/// 喵窝里一台设备的详情：地址、到它走哪条路（本机实时 + 主控补全名字）、对端视角、收发流量与最近握手；
/// 本账号的中继设备（OpenWrt / 飞牛 / Docker）还有中继设置（远程开关家里的中继）与「正在经它中继」的会话。
/// 页面开着时每 3 秒看一次内核状态、15 秒拉一次主控汇总的路径（同「组网」页）。
class MeshDevicePage extends ConsumerStatefulWidget {
  const MeshDevicePage({super.key, required this.deviceId});

  final int deviceId;

  @override
  ConsumerState<MeshDevicePage> createState() => _MeshDevicePageState();
}

class _MeshDevicePageState extends ConsumerState<MeshDevicePage> {
  Timer? _timer;
  final _port = TextEditingController();
  final _endpoints = TextEditingController();
  final _ddns = TextEditingController();
  bool _enabled = false;
  String _share = 'self';
  bool _loaded = false;
  bool _saving = false;
  String? _error;
  DateTime? _savedOnAt;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      if (!mounted) return;
      final c = ref.read(meshProvider.notifier);
      unawaited(c.tick(devicesEvery: Duration.zero));
      await c.pollPaths(every: Duration.zero);
      if (mounted && ref.read(meshProvider).relayDevice(widget.deviceId) != null) await _load();
    });
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted && TickerMode.getValuesNotifier(context).value.enabled) {
        final c = ref.read(meshProvider.notifier);
        unawaited(c.tick(devicesEvery: const Duration(seconds: 15)));
        unawaited(c.pollPaths());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _port.dispose();
    _endpoints.dispose();
    _ddns.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final err = await ref.read(meshProvider.notifier).loadRelays();
    if (!mounted) return;
    final c = ref.read(meshProvider).relays.firstWhereOrNull((r) => r.deviceId == widget.deviceId);
    setState(() {
      _error = err;
      if (c != null) _fill(c);
      _loaded = err == null;
    });
  }

  void _fill(MeshRelayConfig c) {
    _enabled = c.enabled;
    _port.text = '${c.port}';
    _endpoints.text = c.staticEndpoints.join('\n');
    _ddns.text = c.ddnsHost;
    _share = c.share;
  }

  Future<void> _save() async {
    if (_saving) return;
    final port = parseMeshRelayPort(_port.text);
    final eps = parseMeshStaticEndpoints(_endpoints.text);
    final err = port.error ?? eps.error;
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final r = await ref.read(meshProvider.notifier).saveRelay(
      widget.deviceId,
      enabled: _enabled,
      port: port.port!,
      staticEndpoints: eps.endpoints,
      ddnsHost: _ddns.text.trim(),
      share: _share,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = r;
      if (r != null && r.contains('全员共享')) _share = 'self';
      if (r == null) _savedOnAt = _enabled ? DateTime.now() : null;
    });
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    globalState.showNotifier('已复制 $text');
  }

  @override
  Widget build(BuildContext context) {
    final mm = context.mm;
    final state = ref.watch(meshProvider);
    final nodeId = ref.watch(meowSettingProvider.select((s) => s.mesh.nodeId));
    final device = [...state.devices, ...state.sharedDevices].firstWhereOrNull((d) => d.id == widget.deviceId);
    if (device == null) {
      return const MeSubPage.list(title: '设备', children: [MeCaption('主控的设备列表里没有这台设备了。')]);
    }
    final self = state.selfDevice(nodeId);
    final selfIp = state.selfAddress(nodeId);
    final local = state.pathOf(device);
    final route = meshPathLabel(local: local, paths: state.paths, deviceId: device.id, deviceIp: device.ipv4, selfId: self?.id, selfIp: selfIp);
    final link = state.paths?.links.firstWhereOrNull((l) {
      final other = l.otherEnd(deviceId: self?.id, ip: selfIp);
      return other != null && ((other.isDevice && other.id == device.id) || (device.ipv4.isNotEmpty && other.ip == device.ipv4));
    });
    final relay = state.relayDevice(device.id);
    final config = state.relays.firstWhereOrNull((r) => r.deviceId == device.id);
    final canShare = state.deviceRelay?.canShare == true;
    return MeSubPage.list(
      title: device.name,
      children: [
        MeSection(
          children: [
            if (device.ipv4.isNotEmpty) MeRow(label: '地址', value: device.ipv4, mono: true, onTap: () => _copy(device.ipv4)),
            if (device.dnsName.isNotEmpty) MeRow(label: 'DNS 名', value: device.dnsName, mono: true, onTap: () => _copy(device.dnsName)),
            MeRow(
              label: '路径',
              trailing: Text(
                route == null
                    ? (device.online ? (local?.pathText ?? '在线') : '离线')
                    : (route.stale && route.at != null ? '${route.text} · ${fmtRelative(route.at!.toLocal())}' : route.text),
                textAlign: TextAlign.end,
                style: TextStyle(fontSize: MeowFont.footnote, color: route?.stale == true ? mm.t3 : mm.t2),
              ),
            ),
            if (link != null)
              MeRow(
                label: '主控看到的',
                subtitle: switch (link.reportedBy) {
                  'both' => '两端都上报了',
                  'a' || 'b' => '只有一端上报',
                  _ => null,
                },
                value: [
                  meshPathLabel(paths: MeshPaths(links: [link]), deviceId: device.id, deviceIp: device.ipv4, selfId: self?.id, selfIp: selfIp)?.text ?? '',
                  if (link.reportedAt != null) fmtRelative(link.reportedAt!.toLocal()),
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
            if (local?.rxBytes != null || local?.txBytes != null)
              MeRow(label: '收 / 发', value: '${fmtSize(local?.rxBytes ?? 0)} / ${fmtSize(local?.txBytes ?? 0)}'),
            if (local?.lastHandshake case final hs?) MeRow(label: '最近握手', value: fmtRelative(hs.toLocal())),
          ],
        ),
        if (relay != null) ...[
          const SizedBox(height: 12),
          MeSection(
            title: '作为喵窝中继',
            note: config == null ? null : meshRelayStateText(config.state, message: config.message, pendingSince: _savedOnAt),
            children: [
              if (!_loaded)
                MeRow(
                  label: _error ?? '读取中继设置…',
                  trailing: _error == null ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                  onTap: _error == null ? null : () => unawaited(_load()),
                )
              else ...[
                MeSwitchRow(
                  label: '作为喵窝中继',
                  subtitle: '打不通直连的两台设备经这台转发（流量仍端到端加密）',
                  subtitleMaxLines: null,
                  value: _enabled,
                  onChanged: _saving ? null : (v) => setState(() => _enabled = v),
                ),
                if (_enabled) ...[
                  _Field(label: 'UDP 端口', controller: _port, hint: '40000', keyboard: TextInputType.number),
                  _Field(label: '静态地址（可选，每行一个 IP:端口，最多 4 个）', controller: _endpoints, hint: '203.0.113.7:40000', lines: 3),
                  _Field(label: 'DDNS 域名（可选）', controller: _ddns, hint: 'home.example.com'),
                  if (canShare)
                    MeSwitchRow(
                      label: '网络里所有人都能用',
                      subtitle: '关着时只给本账号的设备与本账号可访问的服务器用',
                      subtitleMaxLines: null,
                      value: _share == 'all',
                      onChanged: _saving ? null : (v) => setState(() => _share = v ? 'all' : 'self'),
                    ),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Text(_error!, style: TextStyle(fontSize: MeowFont.caption, color: mm.slow)),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 12, 10),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: _saving ? null : () => unawaited(_save()),
                      child: _saving ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('保存'),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (_enabled && _loaded)
            MeCaption('设备在路由器后面时，要在上级路由器上把 UDP ${parseMeshRelayPort(_port.text).port ?? 40000} 映射到这台设备，并把映射后的外网地址填进静态地址。'),
          const SizedBox(height: 12),
          MeSection(
            title: '正在经它中继',
            children: [
              if (relay.sessions.isEmpty && relay.unmatchedSessions == 0) const MeRow(label: '没有'),
              for (final s in relay.sessions)
                MeRow(
                  label: '${_endName(s.a)} ↔ ${_endName(s.b)}',
                  subtitle: s.since == null ? null : '从 ${fmtRelative(s.since!.toLocal())}开始',
                  value: fmtSize(s.bytes),
                ),
              if (relay.unmatchedSessions > 0) MeRow(label: '另有 ${relay.unmatchedSessions} 个未识别的连接'),
            ],
          ),
        ],
      ],
    );
  }

  static String _endName(MeshLinkEnd e) => e.type == 'other' ? '其他用户' : (e.name.isEmpty ? '#${e.id ?? '-'}' : e.name);
}

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.controller, this.hint, this.keyboard, this.lines = 1});

  final String label;
  final TextEditingController controller;
  final String? hint;
  final TextInputType? keyboard;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final mm = context.mm;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: TextStyle(fontSize: MeowFont.caption, color: mm.t2)),
          TextField(
            controller: controller,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: lines > 1 ? TextInputType.multiline : keyboard,
            minLines: 1,
            maxLines: lines,
            style: MeowFont.mono(size: MeowFont.footnote, color: mm.t1),
            decoration: InputDecoration(isDense: true, hintText: hint),
          ),
        ],
      ),
    );
  }
}
