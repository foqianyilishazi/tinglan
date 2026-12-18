import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

@Native<Pointer<Utf8> Function(Pointer<Utf8>)>(symbol: 'openm_call')
external Pointer<Utf8> _call(Pointer<Utf8> message);

@Native<Void Function(Pointer<Utf8>)>(symbol: 'openm_free')
external void _free(Pointer<Utf8> result);

/// Run file probes and large search responses in a worker isolate.
Object? nativeRequest(Map<String, Object?> request) {
  final input = jsonEncode(request).toNativeUtf8();
  Pointer<Utf8> result = nullptr;
  try {
    result = _call(input);
    return result == nullptr ? null : jsonDecode(result.toDartString());
  } finally {
    malloc.free(input);
    if (result != nullptr) _free(result);
  }
}
