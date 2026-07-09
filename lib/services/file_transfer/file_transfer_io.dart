import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import '../device_identity/device_identity.dart';
import '../transfer_encryption.dart';
import '../transfer_integrity.dart';
import 'resumable_transfer.dart';
import 'selected_transfer_file.dart';

const _maxTransferAttempts = 3;

class FileTransferService {
  Future<SelectedTransferFile?> pickFile() async {
    final files = await pickFiles();
    return files.isEmpty ? null : files.first;
  }

  Future<List<SelectedTransferFile>> pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      withData: false,
      withReadStream: false,
    );

    return [
      for (final file in result?.files ?? const <PlatformFile>[])
        if (file.path != null && file.path!.isNotEmpty)
          SelectedTransferFile(
            name: file.name,
            path: file.path!,
            size: file.size,
          ),
    ];
  }

  Future<void> sendFile({
    required SelectedTransferFile file,
    required String targetIp,
    required int targetPort,
    required bool encrypted,
    String? targetIdentityPublicKey,
    String? targetIdentityFingerprint,
    required void Function(TransferProgress progress) onProgress,
  }) async {
    final source = File(file.path);
    final total = await source.length();
    final sha256Hex = await sha256HexForFile(source);
    final transferId = buildResumableTransferId(
      fileName: file.name,
      size: total,
      sha256Hex: sha256Hex,
    );
    final client = HttpClient();
    final stopwatch = Stopwatch()..start();

    try {
      Object? lastError;
      for (var attempt = 1; attempt <= _maxTransferAttempts; attempt++) {
        final approval = await _requestTransferApproval(
          client: client,
          file: file,
          total: total,
          targetIp: targetIp,
          targetPort: targetPort,
          encrypted: encrypted,
          targetIdentityPublicKey: targetIdentityPublicKey,
          targetIdentityFingerprint: targetIdentityFingerprint,
          sha256Hex: sha256Hex,
          transferId: transferId,
        );

        try {
          await _uploadApprovedFile(
            client: client,
            source: source,
            file: file,
            total: total,
            targetIp: targetIp,
            targetPort: targetPort,
            sha256Hex: sha256Hex,
            transferId: transferId,
            approval: approval,
            stopwatch: stopwatch,
            onProgress: onProgress,
          );
          return;
        } catch (error) {
          lastError = error;
          if (attempt >= _maxTransferAttempts ||
              !_isRetryableUploadError(error)) {
            rethrow;
          }
        }
      }
      if (lastError != null) throw lastError;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _uploadApprovedFile({
    required HttpClient client,
    required File source,
    required SelectedTransferFile file,
    required int total,
    required String targetIp,
    required int targetPort,
    required String? sha256Hex,
    required String transferId,
    required _TransferApproval approval,
    required Stopwatch stopwatch,
    required void Function(TransferProgress progress) onProgress,
  }) async {
    final resumeOffset = approval.resumeOffset.clamp(0, total);
    final remaining = total - resumeOffset;

    void reportProgress(int plainBytesSent) {
      final visibleBytes = total > 0 && plainBytesSent >= total
          ? total - 1
          : plainBytesSent;
      final seconds = stopwatch.elapsedMilliseconds / 1000;
      onProgress(
        TransferProgress(
          sentBytes: visibleBytes,
          totalBytes: total,
          speedBytesPerSecond: seconds <= 0 ? 0 : visibleBytes / seconds,
        ),
      );
    }

    if (resumeOffset > 0 || remaining == 0) {
      reportProgress(resumeOffset);
    }

    final request = await client.postUrl(
      Uri.parse('http://$targetIp:$targetPort/api/transfer/upload'),
    );
    request.bufferOutput = false;
    request.headers
      ..contentType = ContentType.binary
      ..set('File-Name', Uri.encodeComponent(file.name))
      ..set('File-Size', total.toString())
      ..set('Transfer-Id', transferId)
      ..set('Transfer-Offset', resumeOffset.toString())
      ..set('Transfer-Token', approval.token)
      ..set(
        'Transfer-Encrypted',
        approval.encryptionSession != null ? 'aes-256-gcm' : 'none',
      );
    if (sha256Hex != null) {
      request.headers.set('File-Sha256', sha256Hex);
    }

    var sent = resumeOffset;
    final encryptionSession = approval.encryptionSession;
    if (encryptionSession != null) {
      await writeEncryptedFile(
        source: source,
        session: encryptionSession,
        startOffset: resumeOffset,
        initialPlainBytesSent: resumeOffset,
        addChunk: (chunk) async {
          request.add(chunk);
          await request.flush();
        },
        onPlainBytesSent: reportProgress,
      );
    } else {
      request.contentLength = remaining;
      await for (final chunk in source.openRead(resumeOffset)) {
        request.add(chunk);
        await request.flush();
        sent += chunk.length;
        reportProgress(sent);
      }
    }

    final response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = await response.transform(systemEncoding.decoder).join();
      throw HttpException(
        '上传失败：HTTP ${response.statusCode} ${message.trim()}',
        uri: request.uri,
      );
    }
    final seconds = stopwatch.elapsedMilliseconds / 1000;
    onProgress(
      TransferProgress(
        sentBytes: total,
        totalBytes: total,
        speedBytesPerSecond: seconds <= 0 ? 0 : total / seconds,
      ),
    );
  }

  Future<_TransferApproval> _requestTransferApproval({
    required HttpClient client,
    required SelectedTransferFile file,
    required int total,
    required String targetIp,
    required int targetPort,
    required bool encrypted,
    required String? targetIdentityPublicKey,
    required String? targetIdentityFingerprint,
    required String? sha256Hex,
    required String transferId,
  }) async {
    final encryptionInitiator = encrypted
        ? await newTransferEncryptionInitiator()
        : null;
    final identityStore = DeviceIdentityStore();
    final localIdentity = encrypted ? await identityStore.loadOrCreate() : null;
    final encryptionOffer = encryptionInitiator?.toJson();
    final offerSignature = encrypted && encryptionOffer != null
        ? await identityStore.sign(
            transferOfferAuthMessage(
              fileName: file.name,
              size: total,
              sha256Hex: sha256Hex,
              encryption: encryptionOffer,
            ),
          )
        : null;
    final request = await client.postUrl(
      Uri.parse('http://$targetIp:$targetPort/api/transfer/request'),
    );
    request.headers.contentType = ContentType.json;
    final requestPayload = <String, Object?>{
      'fileName': file.name,
      'size': total,
      'encrypted': encrypted,
      'transferId': transferId,
      'resumable': true,
    };
    if (sha256Hex != null) {
      requestPayload['sha256'] = sha256Hex;
    }
    if (encryptionOffer != null) {
      requestPayload['encryption'] = encryptionOffer;
    }
    if (localIdentity != null) {
      requestPayload['identity'] = {
        'deviceId': localIdentity.deviceId,
        'publicKey': localIdentity.publicKeyBase64,
        'fingerprint': localIdentity.fingerprint,
      };
    }
    if (offerSignature != null) {
      requestPayload['auth'] = {
        'algorithm': 'ed25519',
        'signature': offerSignature,
      };
    }
    request.write(jsonEncode(requestPayload));

    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(_approvalErrorMessage(response.statusCode, body));
    }

    final payload = jsonDecode(body) as Map<String, Object?>;
    final token = payload['token'] as String?;
    if (token == null || token.isEmpty) {
      throw const HttpException('接收方未返回传输授权');
    }

    final encryptionSession = encrypted
        ? await encryptionInitiator?.complete(payload['encryption'])
        : null;
    if (encrypted && encryptionSession == null) {
      throw const HttpException('接收方未返回加密会话');
    }
    if (encrypted) {
      final responseIdentity = payload['identity'];
      final responseAuth = payload['auth'];
      final responsePublicKey = _publicKeyFromIdentity(responseIdentity);
      final expectedPublicKey =
          targetIdentityPublicKey?.trim().isNotEmpty == true
          ? targetIdentityPublicKey!.trim()
          : responsePublicKey;
      final expectedFingerprint =
          targetIdentityFingerprint?.trim().isNotEmpty == true
          ? normalizeFingerprint(targetIdentityFingerprint!)
          : null;
      final actualFingerprint = responsePublicKey == null
          ? null
          : fingerprintForPublicKey(responsePublicKey);
      if (expectedPublicKey == null || responsePublicKey != expectedPublicKey) {
        throw const HttpException('接收方设备身份与发现信息不一致');
      }
      final verifiedPublicKey = expectedPublicKey;
      if (expectedFingerprint != null &&
          actualFingerprint != expectedFingerprint) {
        throw const HttpException('接收方设备指纹与发现信息不一致');
      }
      final answerSignature = _signatureFromAuth(responseAuth);
      if (answerSignature == null || offerSignature == null) {
        throw const HttpException('接收方未返回身份签名');
      }
      final verified = await identityStore.verify(
        message: transferAnswerAuthMessage(
          offerSignature: offerSignature,
          encryption: payload['encryption'],
        ),
        signatureBase64: answerSignature,
        publicKeyBase64: verifiedPublicKey,
      );
      if (!verified) {
        throw const HttpException('接收方身份签名校验失败');
      }
    }
    return _TransferApproval(
      token: token,
      resumeOffset: _intFromPayload(
        payload['resumeOffset'],
      ).clamp(0, total).toInt(),
      encryptionSession: encryptionSession,
    );
  }

  String _approvalErrorMessage(int statusCode, String body) {
    if (statusCode == HttpStatus.forbidden) {
      return '接收方已拒绝接收文件';
    }
    if (statusCode == HttpStatus.requestTimeout) {
      return '接收方确认超时';
    }
    final message = body.trim();
    if (message.isEmpty) return '接收方确认失败：HTTP $statusCode';
    return '接收方确认失败：HTTP $statusCode $message';
  }
}

String? _publicKeyFromIdentity(Object? identity) {
  if (identity is! Map) return null;
  final publicKey = identity['publicKey']?.toString().trim();
  return publicKey == null || publicKey.isEmpty ? null : publicKey;
}

String? _signatureFromAuth(Object? auth) {
  if (auth is! Map) return null;
  if (auth['algorithm'] != 'ed25519') return null;
  final signature = auth['signature']?.toString().trim();
  return signature == null || signature.isEmpty ? null : signature;
}

int _intFromPayload(Object? value) {
  return switch (value) {
    final int number => number,
    final num number => number.toInt(),
    final String text => int.tryParse(text) ?? 0,
    _ => 0,
  };
}

bool _isRetryableUploadError(Object error) {
  if (error is SocketException || error is TimeoutException) return true;
  if (error is! HttpException) return false;
  final message = error.message;
  if (message.contains('HTTP 400') || message.contains('HTTP 403')) {
    return false;
  }
  return true;
}

class _TransferApproval {
  const _TransferApproval({
    required this.token,
    required this.resumeOffset,
    required this.encryptionSession,
  });

  final String token;
  final int resumeOffset;
  final TransferEncryptionSession? encryptionSession;
}
