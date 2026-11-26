import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

class RustBindings {
  static final instance = RustBindings._();
  final DynamicLibrary _library;
  late final _call = _library.lookupFunction<Pointer<Utf8> Function(Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Utf8>)>('meow_action');
  late final _free = _library.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('meow_free');
  late final _subscribe = _library.lookupFunction<
      Void Function(Int64, Pointer<NativeFunction<Int8 Function(Int64, Pointer<Dart_CObject>)>>),
      void Function(int, Pointer<NativeFunction<Int8 Function(Int64, Pointer<Dart_CObject>)>>)>('meow_subscribe');
  ReceivePort? _events;

  RustBindings._() : _library = DynamicLibrary.open(
    Platform.isAndroid ? 'libmeow_rust_tunnel.so' :
    Platform.isWindows ? path.join(path.dirname(Platform.resolvedExecutable), 'meow_rust_tunnel.dll') :
    path.join(path.dirname(Platform.resolvedExecutable), 'lib', 'libmeow_rust_tunnel.so'));

  String call(String request) {
    final input = request.toNativeUtf8();
    try {
      final output = _call(input);
      if (output == nullptr) throw StateError('Rust 控制请求超过大小限制');
      try { return output.toDartString(); } finally { _free(output); }
    } finally { malloc.free(input); }
  }

  dynamic value(String method, [dynamic data]) {
    final r = jsonDecode(call(jsonEncode({'id': '', 'method': method, 'data': data})));
    if (r['code'] != 0) throw StateError(r['data'].toString());
    return r['data'];
  }

  static Future<String> dispatch(String request) {
    // Latency probes and configuration parsing can block on a socket or file.
    return Isolate.run(() => RustBindings.instance.call(request));
  }

  /// 订阅内核事件（日志、延迟结果、连接关闭等）：内核每产生一条就经原生端口直接投递过来，
  /// 以前是每次请求之后再发一个 events 请求把攒着的整批取走。再次调用会换掉上一个订阅。
  void subscribe(void Function(String) emit) {
    _events?.close();
    final port = ReceivePort();
    port.listen((message) {
      if (message is String) emit(message);
    });
    _events = port;
    _subscribe(port.sendPort.nativePort, NativeApi.postCObject);
  }
}

