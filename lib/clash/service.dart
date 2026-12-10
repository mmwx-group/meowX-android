import 'package:meowx/common/common.dart';
import 'interface.dart';
import 'rust_bindings.dart';

class ClashService extends ClashHandlerInterface {
  @override
  bool get waitsForNativeLifecycle => true;

  // Native reads an atomic timestamp and the active adapter, without waiting for UAC.
  ({DateTime? start, bool tun}) get desktopRuntime {
    final state = RustBindings.instance.value('getDesktopRuntime') as Map;
    final ms = state['start'] as int;
    return (
      start: ms == 0 ? null : DateTime.fromMillisecondsSinceEpoch(ms),
      tun: state['tun'] == true,
    );
  }

  @override
  Future<bool> preload() async { RustBindings.instance.subscribe(handleMessage); return true; }
  @override
  Future<void> sendMessage(String request) async {
    final reply = await RustBindings.dispatch(request);
    handleMessage(reply);
  }
  @override
  Future<void> reStart() async { await destroy(); await preload(); }
  @override
  Future<bool> destroy() async => RustBindings.instance.value('shutdown') as bool;
  Future<bool> checkCoreHealth({Duration timeout = const Duration(seconds: 2)}) async =>
    RustBindings.instance.value('getIsInit') as bool;
}

final clashService = system.isDesktop ? ClashService() : null;
