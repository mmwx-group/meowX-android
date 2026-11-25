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

  void drain(void Function(String) emit) {
    for (final event in value('events') as List) { emit(jsonEncode(event)); }
  }
}

