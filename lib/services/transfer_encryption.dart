import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const encryptedTransferAlgorithm = 'aes-256-gcm';
const encryptedTransferHandshakeAlgorithm = 'x25519-hkdf-sha256-aes-256-gcm';
const encryptedTransferChunkSize = 256 * 1024;

const _magic = [0x41, 0x4C, 0x4E, 0x4B, 0x45, 0x4E, 0x43, 0x31];
const _nonceLength = 12;
const _handshakeNonceLength = 32;
const _x25519PublicKeyLength = 32;
const _macLength = 16;
const _maxCipherTextLength = encryptedTransferChunkSize;
const _hkdfInfo = 'airlink transfer encryption v1';

final _aesGcm = AesGcm.with256bits();
final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
final _random = Random.secure();
final _x25519 = X25519();

class TransferEncryptionSession {
  const TransferEncryptionSession({required this.keyBytes});

  final List<int> keyBytes;
}

class TransferEncryptionInitiator {
  const TransferEncryptionInitiator({
    required SimpleKeyPair keyPair,
    required this.publicKeyBytes,
    required this.nonce,
  }) : _keyPair = keyPair;

  final SimpleKeyPair _keyPair;
  final List<int> publicKeyBytes;
  final List<int> nonce;

  Map<String, Object?> toJson() {
    return {
      'algorithm': encryptedTransferHandshakeAlgorithm,
      'publicKey': base64Encode(publicKeyBytes),
      'nonce': base64Encode(nonce),
    };
  }

  Future<TransferEncryptionSession> complete(Object? response) async {
    final parsed = _parseHandshakePayload(response);
    return _deriveSession(
      localKeyPair: _keyPair,
      remotePublicKeyBytes: parsed.publicKeyBytes,
      salt: [...nonce, ...parsed.nonce],
    );
  }
}

class TransferEncryptionAnswer {
  const TransferEncryptionAnswer({
    required this.session,
    required this.publicKeyBytes,
    required this.nonce,
  });

  final TransferEncryptionSession session;
  final List<int> publicKeyBytes;
  final List<int> nonce;

  Map<String, Object?> toJson() {
    return {
      'algorithm': encryptedTransferHandshakeAlgorithm,
      'publicKey': base64Encode(publicKeyBytes),
      'nonce': base64Encode(nonce),
    };
  }
}

class _HandshakePayload {
  const _HandshakePayload({required this.publicKeyBytes, required this.nonce});

  final List<int> publicKeyBytes;
  final List<int> nonce;
}

Future<TransferEncryptionInitiator> newTransferEncryptionInitiator() async {
  final keyPair = await _x25519.newKeyPair();
  final publicKey = await keyPair.extractPublicKey();
  return TransferEncryptionInitiator(
    keyPair: keyPair,
    publicKeyBytes: publicKey.bytes,
    nonce: _randomBytes(_handshakeNonceLength),
  );
}

Future<TransferEncryptionAnswer> answerTransferEncryptionOffer(
  Object? offer,
) async {
  final parsed = _parseHandshakePayload(offer);
  final keyPair = await _x25519.newKeyPair();
  final publicKey = await keyPair.extractPublicKey();
  final nonce = _randomBytes(_handshakeNonceLength);
  final session = await _deriveSession(
    localKeyPair: keyPair,
    remotePublicKeyBytes: parsed.publicKeyBytes,
    salt: [...parsed.nonce, ...nonce],
  );
  return TransferEncryptionAnswer(
    session: session,
    publicKeyBytes: publicKey.bytes,
    nonce: nonce,
  );
}

TransferEncryptionSession newTransferEncryptionSession() {
  return TransferEncryptionSession(
    keyBytes: List<int>.generate(32, (_) => _random.nextInt(256)),
  );
}

List<int> transferOfferAuthMessage({
  required String fileName,
  required int size,
  required String? sha256Hex,
  required Object? encryption,
}) {
  return utf8.encode(
    jsonEncode({
      'role': 'offer',
      'fileName': fileName,
      'size': size,
      'sha256': sha256Hex?.toLowerCase(),
      'encryption': encryption,
    }),
  );
}

List<int> transferAnswerAuthMessage({
  required String offerSignature,
  required Object? encryption,
}) {
  return utf8.encode(
    jsonEncode({
      'role': 'answer',
      'offerSignature': offerSignature,
      'encryption': encryption,
    }),
  );
}

_HandshakePayload _parseHandshakePayload(Object? value) {
  if (value is! Map) {
    throw const FormatException('Missing encryption handshake');
  }
  if (value['algorithm'] != encryptedTransferHandshakeAlgorithm) {
    throw const FormatException('Unsupported encryption handshake');
  }

  final encodedPublicKey = value['publicKey'] as String?;
  final encodedNonce = value['nonce'] as String?;
  if (encodedPublicKey == null ||
      encodedPublicKey.isEmpty ||
      encodedNonce == null ||
      encodedNonce.isEmpty) {
    throw const FormatException('Incomplete encryption handshake');
  }

  final publicKeyBytes = base64Decode(encodedPublicKey);
  final nonce = base64Decode(encodedNonce);
  if (publicKeyBytes.length != _x25519PublicKeyLength) {
    throw const FormatException('Invalid encryption public key length');
  }
  if (nonce.length != _handshakeNonceLength) {
    throw const FormatException('Invalid encryption nonce length');
  }
  return _HandshakePayload(publicKeyBytes: publicKeyBytes, nonce: nonce);
}

Future<TransferEncryptionSession> _deriveSession({
  required SimpleKeyPair localKeyPair,
  required List<int> remotePublicKeyBytes,
  required List<int> salt,
}) async {
  final remotePublicKey = SimplePublicKey(
    remotePublicKeyBytes,
    type: KeyPairType.x25519,
  );
  final sharedSecret = await _x25519.sharedSecretKey(
    keyPair: localKeyPair,
    remotePublicKey: remotePublicKey,
  );
  final derivedKey = await _hkdf.deriveKey(
    secretKey: sharedSecret,
    nonce: salt,
    info: utf8.encode(_hkdfInfo),
  );
  return TransferEncryptionSession(keyBytes: derivedKey.bytes);
}

List<int> _randomBytes(int length) {
  return List<int>.generate(length, (_) => _random.nextInt(256));
}

Future<void> writeEncryptedFile({
  required File source,
  required TransferEncryptionSession session,
  required FutureOr<void> Function(List<int> chunk) addChunk,
  required void Function(int plainBytesSent) onPlainBytesSent,
  int startOffset = 0,
  int initialPlainBytesSent = 0,
}) async {
  final secretKey = SecretKey(session.keyBytes);
  await addChunk(_magic);

  var sent = initialPlainBytesSent;
  await for (final fileChunk in source.openRead(startOffset)) {
    var offset = 0;
    while (offset < fileChunk.length) {
      final end = min(offset + encryptedTransferChunkSize, fileChunk.length);
      final plainChunk = fileChunk.sublist(offset, end);
      final secretBox = await _aesGcm.encrypt(plainChunk, secretKey: secretKey);
      await addChunk(_encodeFrame(secretBox));

      sent += plainChunk.length;
      onPlainBytesSent(sent);
      offset = end;
    }
  }
}

Future<int> readEncryptedUpload({
  required Stream<List<int>> source,
  required TransferEncryptionSession session,
  required IOSink sink,
  void Function(List<int> chunk)? onPlainChunk,
}) async {
  final secretKey = SecretKey(session.keyBytes);
  var buffer = Uint8List(0);
  var offset = 0;
  var magicRead = false;
  var received = 0;

  void append(List<int> chunk) {
    final remaining = buffer.length - offset;
    final next = Uint8List(remaining + chunk.length);
    if (remaining > 0) {
      next.setRange(0, remaining, buffer, offset);
    }
    next.setRange(remaining, next.length, chunk);
    buffer = next;
    offset = 0;
  }

  void compactIfNeeded() {
    if (offset == 0) return;
    if (offset == buffer.length) {
      buffer = Uint8List(0);
      offset = 0;
      return;
    }
    if (offset < encryptedTransferChunkSize) return;

    buffer = Uint8List.fromList(buffer.sublist(offset));
    offset = 0;
  }

  Future<void> processAvailableFrames() async {
    while (true) {
      final available = buffer.length - offset;
      if (!magicRead) {
        if (available < _magic.length) return;
        final magic = buffer.sublist(offset, offset + _magic.length);
        if (!_listEquals(magic, _magic)) {
          throw const FormatException('Invalid encrypted transfer header');
        }
        offset += _magic.length;
        magicRead = true;
        compactIfNeeded();
        continue;
      }

      if (available < 4 + _nonceLength + _macLength) return;
      final cipherTextLength = _readUint32(buffer, offset);
      if (cipherTextLength <= 0 || cipherTextLength > _maxCipherTextLength) {
        throw const FormatException('Invalid encrypted transfer frame size');
      }

      final frameLength = 4 + _nonceLength + _macLength + cipherTextLength;
      if (available < frameLength) return;

      final nonceStart = offset + 4;
      final macStart = nonceStart + _nonceLength;
      final cipherTextStart = macStart + _macLength;
      final frameEnd = offset + frameLength;

      final secretBox = SecretBox(
        buffer.sublist(cipherTextStart, frameEnd),
        nonce: buffer.sublist(nonceStart, macStart),
        mac: Mac(buffer.sublist(macStart, cipherTextStart)),
      );
      final plainChunk = await _aesGcm.decrypt(secretBox, secretKey: secretKey);
      onPlainChunk?.call(plainChunk);
      sink.add(plainChunk);
      received += plainChunk.length;

      offset = frameEnd;
      compactIfNeeded();
    }
  }

  await for (final chunk in source) {
    append(chunk);
    await processAvailableFrames();
  }

  if (!magicRead) {
    throw const FormatException('Missing encrypted transfer header');
  }
  if (buffer.length != offset) {
    throw const FormatException('Incomplete encrypted transfer frame');
  }
  return received;
}

List<int> _encodeFrame(SecretBox secretBox) {
  final cipherText = secretBox.cipherText;
  if (secretBox.nonce.length != _nonceLength ||
      secretBox.mac.bytes.length != _macLength) {
    throw StateError('Unexpected AES-GCM frame parameters');
  }
  if (cipherText.length > _maxCipherTextLength) {
    throw StateError('Encrypted frame is too large');
  }

  final frame = Uint8List(
    4 + secretBox.nonce.length + secretBox.mac.bytes.length + cipherText.length,
  );
  _writeUint32(frame, 0, cipherText.length);
  var offset = 4;
  frame.setRange(offset, offset + secretBox.nonce.length, secretBox.nonce);
  offset += secretBox.nonce.length;
  frame.setRange(
    offset,
    offset + secretBox.mac.bytes.length,
    secretBox.mac.bytes,
  );
  offset += secretBox.mac.bytes.length;
  frame.setRange(offset, offset + cipherText.length, cipherText);
  return frame;
}

int _readUint32(Uint8List bytes, int offset) {
  return ByteData.sublistView(bytes, offset, offset + 4).getUint32(0);
}

void _writeUint32(Uint8List bytes, int offset, int value) {
  ByteData.sublistView(bytes, offset, offset + 4).setUint32(0, value);
}

bool _listEquals(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}
