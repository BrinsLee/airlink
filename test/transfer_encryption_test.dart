import 'dart:io';
import 'dart:math';

import 'package:airlink/services/device_identity/device_identity_io.dart';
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

  test('E2EE handshake can be bound to long-term device identities', () async {
    final tempDir = await Directory.systemTemp.createTemp('airlink_auth_');
    final senderStore = DeviceIdentityStore.forDirectory(
      Directory('${tempDir.path}/sender'),
    );
    final receiverStore = DeviceIdentityStore.forDirectory(
      Directory('${tempDir.path}/receiver'),
    );

    try {
      final senderIdentity = await senderStore.loadOrCreate();
      final receiverIdentity = await receiverStore.loadOrCreate();
      final initiator = await newTransferEncryptionInitiator();
      final offer = initiator.toJson();
      final offerSignature = await senderStore.sign(
        transferOfferAuthMessage(
          fileName: 'photo.jpg',
          size: 1024,
          sha256Hex:
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          encryption: offer,
        ),
      );

      expect(
        await receiverStore.verify(
          message: transferOfferAuthMessage(
            fileName: 'photo.jpg',
            size: 1024,
            sha256Hex:
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            encryption: offer,
          ),
          signatureBase64: offerSignature,
          publicKeyBase64: senderIdentity.publicKeyBase64,
        ),
        isTrue,
      );

      final answer = await answerTransferEncryptionOffer(offer);
      final answerPayload = answer.toJson();
      final answerSignature = await receiverStore.sign(
        transferAnswerAuthMessage(
          offerSignature: offerSignature,
          encryption: answerPayload,
        ),
      );

      expect(
        await senderStore.verify(
          message: transferAnswerAuthMessage(
            offerSignature: offerSignature,
            encryption: answerPayload,
          ),
          signatureBase64: answerSignature,
          publicKeyBase64: receiverIdentity.publicKeyBase64,
        ),
        isTrue,
      );
      expect(
        (await initiator.complete(answerPayload)).keyBytes,
        answer.session.keyBytes,
      );
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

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

  test('AES-GCM transfer can resume from a plain byte offset', () async {
    final random = Random(11);
    final original = List<int>.generate(
      encryptedTransferChunkSize + 4096,
      (_) => random.nextInt(256),
    );
    const resumeOffset = 7777;
    final tempDir = await Directory.systemTemp.createTemp(
      'airlink_crypto_resume_',
    );
    final source = File('${tempDir.path}/source.bin');
    final target = File('${tempDir.path}/target.bin');

    try {
      await source.writeAsBytes(original);
      await target.writeAsBytes(original.sublist(0, resumeOffset));

      final session = newTransferEncryptionSession();
      final encryptedBytes = <int>[];
      final progress = <int>[];
      await writeEncryptedFile(
        source: source,
        session: session,
        startOffset: resumeOffset,
        initialPlainBytesSent: resumeOffset,
        addChunk: encryptedBytes.addAll,
        onPlainBytesSent: progress.add,
      );

      final sink = target.openWrite(mode: FileMode.append);
      final received = await readEncryptedUpload(
        source: Stream<List<int>>.value(encryptedBytes),
        session: session,
        sink: sink,
      );
      await sink.close();

      expect(received, original.length - resumeOffset);
      expect(progress.first, greaterThan(resumeOffset));
      expect(progress.last, original.length);
      expect(await target.readAsBytes(), original);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
