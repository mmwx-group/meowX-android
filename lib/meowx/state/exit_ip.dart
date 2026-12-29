import 'dart:async';
import 'dart:io';

import 'package:meowx/common/common.dart';
import 'package:meowx/models/models.dart';
import 'package:meowx/state.dart';
import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection.dart' show ConnSource;

/// 出口 IP：两列。
/// - 「国内 · 直连出口」：国内 IP 源（规则模式下命中 GEOIP,CN 走 DIRECT），未连接也能查。
/// - 「国际 · 经 {出站}」：与 iOS 同一个探测地址 cp.cloudflare.com/cdn-cgi/trace，**显式**经核心的本地代理端口发出
///   （不依赖全局 HttpOverrides），查完立刻从连接表里读这条连接实际走的出站，标题里写出来——
///   规则把它判成 DIRECT 时一眼能看出来，而不是悄悄显示成国内 IP。
class ExitIpState {
  const ExitIpState({
    this.domestic,
    this.global,
    this.globalVia,
    this.loadingDomestic = false,
    this.loadingGlobal = false,
    this.switchingNode = false,
  });
  final IpInfo? domestic, global;

  /// 国际探测实际走的出站（节点 / 组名；DIRECT 表示规则让它直连了）
  final String? globalVia;
  final bool loadingDomestic, loadingGlobal, switchingNode;

  ExitIpState copyWith({
    IpInfo? domestic,
    IpInfo? global,
    String? globalVia,
    bool? loadingDomestic,
    bool? loadingGlobal,
    bool? switchingNode,
    bool clearGlobal = false,
    bool clearDomestic = false,
  }) => ExitIpState(
    domestic: clearDomestic ? null : (domestic ?? this.domestic),
    global: clearGlobal ? null : (global ?? this.global),
    // 新探测可能没有查到链路，不能给新的 IP 贴上旧出口名。
    globalVia: clearGlobal ? null : (global != null ? globalVia : globalVia ?? this.globalVia),
    loadingDomestic: loadingDomestic ?? this.loadingDomestic,
    loadingGlobal: loadingGlobal ?? this.loadingGlobal,
    switchingNode: switchingNode ?? this.switchingNode,
  );
}

const _traceHosts = ['cp.cloudflare.com', 'www.cloudflare.com'];

/// 解析 Cloudflare trace（`ip=…` / `loc=…` 逐行）。
IpInfo? parseCloudflareTrace(String body) {
  String ip = '', loc = '';
  for (final line in body.split('\n')) {
    if (line.startsWith('ip=')) ip = line.substring(3).trim();
    if (line.startsWith('loc=')) loc = line.substring(4).trim();
  }
  return ip.isEmpty ? null : IpInfo(ip: ip, countryCode: loc);
}

/// 探测完成时 HTTP 连接可能已经关闭。仅接受本次本地端口、主机和时间都匹配的连接。
Future<String?> lookupExitVia(ConnSource source, String host, int sourcePort, DateTime started) async {
  bool matches(TrackerInfo c) =>
      c.metadata.host == host && c.metadata.type == 'HTTP' && c.metadata.sourcePort == sourcePort.toString() && !c.start.isBefore(started);
  final live = (await source.list()).firstWhereOrNull(matches);
  if (live != null) return live.chains.firstOrNull;
  final closed = await source.closed();
  return closed?.firstWhereOrNull((entry) => matches(entry.info))?.info.chains.firstOrNull;
}

class ExitIpController extends Notifier<ExitIpState> {
  CancelToken? _token;
  int _seq = 0;

  @override
  ExitIpState build() {
    ref.onDispose(_invalidate);
    return const ExitIpState();
  }

  void _invalidate() {
    ++_seq;
    _token?.cancel();
    _token = null;
  }

  /// 松手时就作废旧读数。防抖会合并连续选点，只允许最后一次切换结束等待。
  void Function() beginNodeSwitch() {
    _invalidate();
    final seq = _seq;
    state = state.copyWith(clearGlobal: true, loadingDomestic: false, loadingGlobal: true, switchingNode: true);
    return () {
      if (seq != _seq || !state.switchingNode) return;
      state = state.copyWith(loadingGlobal: false, switchingNode: false);
    };
  }

  Future<IpInfo?> queryDomestic(CancelToken token) async {
    final result = await request.checkIpDomestic(cancelToken: token, timeout: const Duration(seconds: 6));
    return result.data;
  }

  /// [running] 为 false 时只查国内（国际列显示「未连接」）。
  Future<void> refresh({required bool running}) async {
    // 旧定时器、手动刷新或卡片重建都不能在内核切换完成前探测旧路由。
    if (running && state.switchingNode) return;
    _invalidate();
    final seq = _seq;
    final token = _token = CancelToken();
    state = state.copyWith(loadingDomestic: true, loadingGlobal: running, clearGlobal: !running, switchingNode: false);
    await Future.wait([
      queryDomestic(token)
          .then((ip) {
            if (seq != _seq) return;
            state = state.copyWith(domestic: ip, loadingDomestic: false, clearDomestic: ip == null);
          })
          .catchError((e) {
            if (seq == _seq) state = state.copyWith(loadingDomestic: false);
          }),
      if (running)
        queryGlobal(token)
            .then((r) {
              if (seq != _seq) return;
              state = r == null
                  ? state.copyWith(loadingGlobal: false, clearGlobal: true)
                  : state.copyWith(global: r.$1, globalVia: r.$2, loadingGlobal: false);
            })
            .catchError((Object error) {
              if (seq == _seq) state = state.copyWith(clearGlobal: true, loadingGlobal: false);
            }),
    ]);
  }

  /// 经核心本地代理端口查 Cloudflare trace，并读出这条连接实际走的出站。
  Future<(IpInfo, String?)?> queryGlobal(CancelToken token) async {
    final port = globalState.config.patchClashConfig.mixedPort;
    final dio = Dio(
      BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6), responseType: ResponseType.plain),
    );
    int? localPort;
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient()
          ..findProxy = ((_) => 'PROXY 127.0.0.1:$port')
          ..badCertificateCallback = (_, _, _) => true;
        if (system.isAndroid) {
          client.connectionFactory = (_, proxyHost, proxyPort) async {
            if (proxyHost != '127.0.0.1' || proxyPort != port) throw StateError('Unexpected exit probe proxy');
            final task = await Socket.startConnect(InternetAddress.loopbackIPv4, port);
            return ConnectionTask.fromSocket(
              task.socket.then((socket) {
                localPort = socket.port;
                return socket;
              }),
              task.cancel,
            );
          };
        }
        return client;
      },
    );
    try {
      for (final host in _traceHosts) {
        try {
          final started = DateTime.now();
          final res = await dio.get<String>('http://$host/cdn-cgi/trace', cancelToken: token);
          final info = parseCloudflareTrace(res.data ?? '');
          if (info == null) continue;
          if (token.isCancelled) return null;
          String? via;
          try {
            const source = ConnSource();
            const timeout = Duration(seconds: 2);
            if (system.isAndroid) {
              final origin = localPort;
              if (origin != null) via = await lookupExitVia(source, host, origin, started).timeout(timeout);
            } else {
              final conns = await source.list().timeout(timeout);
              via = conns.where((c) => c.metadata.host == host).lastOrNull?.chains.firstOrNull;
            }
          } catch (_) {}
          return (info, via);
        } catch (e) {
          if (token.isCancelled) return null;
          commonPrint.log('exit ip via $host failed: $e');
        }
      }
      return null;
    } finally {
      dio.close(force: true);
    }
  }

  void clearGlobal() {
    _invalidate();
    state = state.copyWith(clearGlobal: true, loadingDomestic: false, loadingGlobal: false, switchingNode: false);
  }
}

final exitIpProvider = NotifierProvider<ExitIpController, ExitIpState>(ExitIpController.new);
