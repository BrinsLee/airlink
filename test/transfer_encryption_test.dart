import 'dart:io';
import 'dart:math';

import 'package:airlink/services/transfer_encryption.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'X25519 handshake derives the same AES-GCM session on both sides',
    () async {
      final initiator = await newTransferEncryptionInitiator();
      final answer = await answerTransferEncryptionOffer(initiator.toJson());
      final initiatorSession = await initiator.complete(answer.toJson());

      expect(initiatorSession.keyBytes, answer.session.keyBytes);
      expect(initiatorSession.keyBytes, hasLength(32));
    },
  );

  test('AES-GCM transfer frames decrypt back to the original bytes', () async {
    final random = Random(7);
    final original = List<int>.generate(
      encryptedTransferChunkSize + 8192,
      (_) => random.nextInt(256),
    );
    final tempDir = await Directory.systemTemp.createTemp('airlink_crypto_');
    final source = File('${tempDir.path}/source.bin');
    final target = File('${tempDir.path}/target.bin');

    try {
      await source.writeAsBytes(original);

      final session = newTransferEncryptionSession();
      final encryptedBytes = <int>[];
      await writeEncryptedFile(
        source: source,
        session: session,
        addChunk: encryptedBytes.addAll,
        onPlainBytesSent: (_) {},
      );

      final fragments = <List<int>>[];
      for (var offset = 0; offset < encryptedBytes.length; offset += 997) {
        final end = min(offset + 997, encryptedBytes.length);
        fragments.add(encryptedBytes.sublist(offset, end));
      }

      final sink = target.openWrite();
      final received = await readEncryptedUpload(
        source: Stream<List<int>>.fromIterable(fragments),
        session: session,
        sink: sink,
      );
      await sink.close();

      expect(received, original.length);
      expect(await target.readAsBytes(), original);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
