import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:ui';

import 'package:meowx/common/common.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/models/models.dart';
import 'package:meowx/plugins/service.dart';
import 'package:meowx/state.dart';

import 'rust_bindings.dart';
import 'interface.dart';

class ClashLib extends ClashHandlerInterface with AndroidClashInterface {
  static ClashLib? _instance;
  Completer<bool> _canSendCompleter = Completer();
  SendPort? sendPort;
  final receiverPort = ReceivePort();

  ClashLib._internal() {
    _initService();
  }

  @override
  preload() {
    return _canSendCompleter.future;
  }

  Future<void> _initService() async {
    _registerMainPort(receiverPort.sendPort);
    receiverPort.listen((message) {
      if (message is SendPort) {
        if (_canSendCompleter.isCompleted) {
          sendPort = null;
          _canSendCompleter = Completer();
        }
        sendPort = message;
        _canSendCompleter.complete(true);
      } else {
        // MeowX：request 推送按需解、getProxies 原样转交、大回包后台解，见 ClashHandlerInterface.handleMessage
        handleMessage(message as String);
      }
    });
    final alreadyRunning = await service?.isServiceEngineRunning() ?? false;
    if (alreadyRunning) {
      await service?.reconnectIpc();
    } else {
      await service?.destroy();
      await service?.init();
    }
    await _waitForIpc();
  }

  Future<void> _waitForIpc() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final connected = await _canSendCompleter.future
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
      if (connected) return;
      commonPrint.log('ClashLib: IPC attempt ${attempt + 1}/3 failed, retrying...');
      // MeowX：超时后不换 _canSendCompleter——它还没完成，换掉的话 preload() / sendMessage() 早先拿到的
      // 那个 future 就再没有人完成：慢机器上服务引擎 2 秒没连上，main() 会永远停在启动页。
      // 继续等同一个，端口一到监听里就会完成它。
      await service?.reconnectIpc();
    }
    commonPrint.log('ClashLib: IPC failed after 3 attempts');
  }

  void _registerMainPort(SendPort sendPort) {
    IsolateNameServer.removePortNameMapping(mainIsolate);
    IsolateNameServer.registerPortWithName(sendPort, mainIsolate);
  }

  factory ClashLib() {
    _instance ??= ClashLib._internal();
    return _instance!;
  }

  @override
  destroy() async {
    await service?.destroy();
    return true;
  }

  @override
  reStart() {
    _initService();
  }

  @override
  Future<bool> shutdown() async {
    await super.shutdown();
    destroy();
    return true;
  }

  @override
  Future<void> sendMessage(String message) async {
    await _canSendCompleter.future;
    try {
      sendPort?.send(message);
    } catch (e) {
      commonPrint.log('ClashLib: sendMessage failed: $e, reconnecting IPC');
      sendPort = null;
      _canSendCompleter = Completer();
      await service?.reconnectIpc();
      await _waitForIpc();
      sendPort?.send(message);
    }
  }

  // @override
  // Future<bool> stopTun() {
  //   return invoke<bool>(
  //     method: ActionMethod.stopTun,
  //   );
  // }

  @override
  Future<AndroidVpnOptions?> getAndroidVpnOptions() async {
    final res = await invoke<String>(method: ActionMethod.getAndroidVpnOptions);
    if (res.isEmpty) return null;
    return AndroidVpnOptions.fromJson(json.decode(res));
  }

  @override
  Future<bool> updateDns(String value) {
    return invoke<bool>(method: ActionMethod.updateDns, data: value);
  }

  @override
  Future<DateTime?> getRunTime() async {
    final runTimeString = await invoke<String>(method: ActionMethod.getRunTime);
    if (runTimeString.isEmpty) return null;
    return DateTime.fromMillisecondsSinceEpoch(int.parse(runTimeString));
  }

  @override
  Future<String> getCurrentProfileName() {
    return invoke<String>(method: ActionMethod.getCurrentProfileName);
  }
}

class ClashLibHandler {
  static final _instance = ClashLibHandler._();
  ClashLibHandler._();
  factory ClashLibHandler() => _instance;
  RustBindings get _rust => RustBindings.instance;
  /// 内核事件交给谁。设置后由内核直接推送（见 RustBindings.subscribe），不再每次请求后去取。
  set onEvent(void Function(String) emit) => _rust.subscribe(emit);
  Future<String> invokeAction(String request) => RustBindings.dispatch(request);
  void updateDns(String dns) => _rust.value('updateDns', dns);
  void setState(CoreState state) => _rust.value('setState', state.toJson());
  String getCurrentProfileName() => _rust.value('getCurrentProfileName') as String;
  AndroidVpnOptions getAndroidVpnOptions() => AndroidVpnOptions.fromJson(jsonDecode(_rust.value('getAndroidVpnOptions') as String));
  Traffic getTraffic() => Traffic.fromMap(jsonDecode(_rust.value('getTraffic') as String));
  Traffic getTotalTraffic(bool value) => Traffic.fromMap(jsonDecode(_rust.value('getTotalTraffic') as String));
  Future<bool> startListener() async => _rust.value('startListener') as bool;
  Future<bool> stopListener() async => _rust.value('stopListener') as bool;
  DateTime? getRunTime() {
    final ms = int.tryParse(_rust.value('getRunTime') as String);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }
  /// 内核还没设工作目录时先补上（initClash 可以重复调）。冷启动由快捷方式、磁贴或开机自启拉起服务进程时，
  /// 主界面没跑过，以前快捷启动先读订阅配置、后 initClash，读配置那一步就报 core not initialized，代理起不来。
  Future<void> ensureInit() async {
    if (_rust.value('getIsInit') == true) return;
    _rust.value('initClash', InitParams(homeDir: await appPath.homeDirPath, version: await system.version).toJson());
  }
  Future<Map<String, dynamic>> getConfig(
    String id, {
    String? ageSecretKey,
  }) async => readConfigPath(
    await appPath.getProfilePath(id),
    ageSecretKey: ageSecretKey,
  );

  Future<Map<String, dynamic>> readConfigPath(
    String path, {
    String? ageSecretKey,
    String? providerName,
    Map<String, dynamic>? provider,
  }) async {
    await ensureInit();
    final params = {
      'path': path,
      'age-secret-key': ageSecretKey ?? '',
      'provider': ?provider,
      'provider-name': ?providerName,
    };
    return Map<String, dynamic>.from(_rust.value('getConfig', params) as Map);
  }

  Future<String> quickStart(InitParams init, SetupParams setup, CoreState state) async {
    _rust.value('initClash', init.toJson());
    setState(state);
    return _rust.value('setupConfig', setup.toJson()) as String;
  }
}

ClashLib? get clashLib =>
    system.isAndroid && !globalState.isService ? ClashLib() : null;

ClashLibHandler? get clashLibHandler =>
    system.isAndroid && globalState.isService ? ClashLibHandler() : null;
