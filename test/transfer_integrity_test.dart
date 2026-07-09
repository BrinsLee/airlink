import 'dart:io';

import 'package:airlink/services/transfer_integrity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('computes SHA-256 hex for a file', () async {
    final tempDir = await Directory.systemTemp.createTemp('airlink_hash_');
    final file = File('${tempDir.path}/payload.txt');

    try {
      await file.writeAsString('AirLink');

      final digest = await sha256HexForFile(file);

      expect(
        digest,
        '1379d778766b4da2ac929eaaaea27eac83cb33db67dacfdb75321deaf23dbf3e',
      );
      expect(isSha256Hex(digest), isTrue);
      expect(isSha256Hex('not-a-digest'), isFalse);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
