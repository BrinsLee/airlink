import 'dart:convert';

import 'package:crypto/crypto.dart';

String buildResumableTransferId({
  required String fileName,
  required int size,
  required String sha256Hex,
}) {
  final payload = '$fileName\n$size\n${sha256Hex.toLowerCase()}';
  final digest = sha256.convert(utf8.encode(payload)).toString();
  return 'tr-${digest.substring(0, 32)}';
}

String sanitizeTransferId(String value) {
  final sanitized = value.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_').trim();
  return sanitized.isEmpty ? 'tr-unknown' : sanitized;
}
