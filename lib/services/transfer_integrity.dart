import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

Future<String> sha256HexForFile(File file) async {
  final digest = Sha256StreamDigest();

  await for (final chunk in file.openRead()) {
    digest.add(chunk);
  }

  return digest.close();
}

bool isSha256Hex(String value) {
  return RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value);
}

class Sha256StreamDigest {
  final _sink = _DigestResultSink();
  late final ByteConversionSink _input = sha256.startChunkedConversion(_sink);
  var _closed = false;

  void add(List<int> chunk) {
    if (_closed) {
      throw StateError('Digest has already been finalized');
    }
    if (chunk.isNotEmpty) {
      _input.add(chunk);
    }
  }

  String close() {
    if (!_closed) {
      _input.close();
      _closed = true;
    }
    return _sink.takeValue().toString();
  }
}

class _DigestResultSink implements Sink<Digest> {
  Digest? _value;

  Digest takeValue() {
    final result = _value;
    if (result == null) {
      throw StateError('Digest has not been finalized');
    }
    _value = null;
    return result;
  }

  @override
  void add(Digest data) {
    _value = data;
  }

  @override
  void close() {}
}
