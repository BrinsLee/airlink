import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import '../device_identity/device_identity.dart';
import '../file_transfer/resumable_transfer.dart';
import '../platform_downloads.dart';
import '../platform_device_name.dart';
import '../transfer_encryption.dart';
import '../transfer_integrity.dart';

const _transferRequestTimeout = Duration(seconds: 45);
const _uploadTokenTtl = Duration(minutes: 5);

class ReceivedFileInfo {
  const ReceivedFileInfo({
    required this.fileName,
    required this.size,
    required this.path,
    required this.sourceIp,
  });

  final String fileName;
  final int size;
  final String path;
  final String sourceIp;
}

class IncomingTransferRequest {
  const IncomingTransferRequest({
    required this.id,
    required this.fileName,
    required this.size,
    required this.sourceIp,
    required this.createdAt,
    required this.encrypted,
    this.sourceDeviceId,
    this.sourceDeviceName,
    this.sourceIdentityPublicKey,
    this.sourceIdentityFingerprint,
    this.identityVerified = false,
  });

  final String id;
  final String fileName;
  final int size;
  final String sourceIp;
  final DateTime createdAt;
  final bool encrypted;
  final String? sourceDeviceId;
  final String? sourceDeviceName;
  final String? sourceIdentityPublicKey;
  final String? sourceIdentityFingerprint;
  final bool identityVerified;
}

class LocalTransferServer {
  LocalTransferServer({String? deviceName, String? saveDirectory})
    : _deviceNameOverride = _normalizeDeviceName(deviceName),
      _customSaveDirectory = _normalizePath(saveDirectory);

  HttpServer? _server;
  final _receivedController = StreamController<ReceivedFileInfo>.broadcast();
  final _requestController =
      StreamController<IncomingTransferRequest>.broadcast();
  final _pendingRequests = <String, Completer<bool>>{};
  final _approvedUploads = <String, _ApprovedUpload>{};
  final _random = Random.secure();
  final _identityStore = DeviceIdentityStore();
  String? _deviceNameOverride;
  String? _customSaveDirectory;
  LocalDeviceIdentity? _identity;

  Stream<ReceivedFileInfo> get receivedFiles => _receivedController.stream;
  Stream<IncomingTransferRequest> get incomingRequests =>
      _requestController.stream;
  int? get boundPort => _server?.port;

  void updateDeviceName(String? deviceName) {
    _deviceNameOverride = _normalizeDeviceName(deviceName);
  }

  void updateSaveDirectory(String? saveDirectory) {
    _customSaveDirectory = _normalizePath(saveDirectory);
  }

  void updateIdentity(LocalDeviceIdentity? identity) {
    _identity = identity;
  }

  Future<void> start({int port = 53318}) async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server?.listen(_handleRequest);
  }

  Future<void> dispose() async {
    for (final pending in _pendingRequests.values) {
      if (!pending.isCompleted) pending.complete(false);
    }
    _pendingRequests.clear();
    _approvedUploads.clear();
    await _server?.close(force: true);
    await _receivedController.close();
    await _requestController.close();
  }

  void respondToRequest(String requestId, {required bool accepted}) {
    final pending = _pendingRequests.remove(requestId);
    if (pending == null || pending.isCompleted) return;
    pending.complete(accepted);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method == 'GET' && request.uri.path == '/api/device/info') {
        await _handleDeviceInfo(request);
        return;
      }

      if (request.method == 'POST' &&
          request.uri.path == '/api/transfer/upload') {
        await _handleUpload(request);
        return;
      }

      if (request.method == 'POST' &&
          request.uri.path == '/api/transfer/request') {
        await _handleTransferRequest(request);
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      request.response.write('Not found');
      await request.response.close();
    } catch (error) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write(error.toString());
        await request.response.close();
      } catch (_) {
        // The connection may already be closed by the client.
      }
    }
  }

  Future<void> _handleDeviceInfo(HttpRequest request) async {
    final identity = _identity ?? await _identityStore.loadOrCreate();
    _identity = identity;
    final response = {
      'appId': 'airlink',
      'service': 'airlink',
      'deviceId': identity.deviceId,
      'deviceName': _deviceNameOverride ?? await resolvePlatformDeviceName(),
      'deviceType': Platform.operatingSystem,
      'identityPublicKey': identity.publicKeyBase64,
      'identityFingerprint': identity.fingerprint,
      'appVersion': '1.0.0',
      'protocolVersion': 1,
    };
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(response));
    await request.response.close();
  }

  Future<void> _handleTransferRequest(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final payload = jsonDecode(body) as Map<String, Object?>;
    final rawName = payload['fileName'] as String?;
    final encrypted = payload['encrypted'] == true;
    final rawSha256 = payload['sha256'];
    final sha256Hex = rawSha256 is String ? rawSha256 : null;
    final peerIdentity = _parseIdentity(payload['identity']);
    final offerSignature = _signatureFromAuth(payload['auth']);
    final size = switch (payload['size']) {
      final int value => value,
      final num value => value.toInt(),
      final String value => int.tryParse(value) ?? 0,
      _ => 0,
    };

    if (rawName == null || rawName.trim().isEmpty || size < 0) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('Invalid transfer request');
      await request.response.close();
      return;
    }
    if (rawSha256 != null && (sha256Hex == null || !isSha256Hex(sha256Hex))) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('Invalid transfer checksum');
      await request.response.close();
      return;
    }
    TransferEncryptionAnswer? encryptionAnswer;
    var identityVerified = false;
    if (encrypted) {
      try {
        if (peerIdentity == null || offerSignature == null) {
          throw const FormatException('Missing sender identity signature');
        }
        if (fingerprintForPublicKey(peerIdentity.publicKeyBase64) !=
            peerIdentity.fingerprint) {
          throw const FormatException('Sender identity fingerprint mismatch');
        }
        identityVerified = await _identityStore.verify(
          message: transferOfferAuthMessage(
            fileName: rawName,
            size: size,
            sha256Hex: sha256Hex,
            encryption: payload['encryption'],
          ),
          signatureBase64: offerSignature,
          publicKeyBase64: peerIdentity.publicKeyBase64,
        );
        if (!identityVerified) {
          throw const FormatException('Sender identity signature mismatch');
        }
        encryptionAnswer = await answerTransferEncryptionOffer(
          payload['encryption'],
        );
      } on FormatException catch (error) {
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write(error.message);
        await request.response.close();
        return;
      }
    }

    final fileName = _sanitizeFileName(rawName);
    final transferId = _transferIdForRequest(
      payload: payload,
      fileName: rawName,
      size: size,
      sha256Hex: sha256Hex,
    );
    final resumeOffset = await _resumeOffsetFor(
      transferId: transferId,
      expectedSize: size,
    );
    final requestId = _newToken('req');
    final sourceIp =
        request.connectionInfo?.remoteAddress.address ?? 'unknown source';
    final decision = Completer<bool>();
    _pendingRequests[requestId] = decision;
    _requestController.add(
      IncomingTransferRequest(
        id: requestId,
        fileName: fileName,
        size: size,
        sourceIp: sourceIp,
        createdAt: DateTime.now(),
        encrypted: encrypted,
        sourceDeviceId: peerIdentity?.deviceId,
        sourceDeviceName: peerIdentity?.deviceName,
        sourceIdentityPublicKey: peerIdentity?.publicKeyBase64,
        sourceIdentityFingerprint: peerIdentity?.fingerprint,
        identityVerified: identityVerified,
      ),
    );

    final accepted = await decision.future.timeout(
      _transferRequestTimeout,
      onTimeout: () {
        _pendingRequests.remove(requestId);
        return false;
      },
    );

    request.response.headers.contentType = ContentType.json;
    if (!accepted) {
      request.response.statusCode = HttpStatus.forbidden;
      request.response.write(
        jsonEncode({'accepted': false, 'message': 'Transfer rejected'}),
      );
      await request.response.close();
      return;
    }

    final token = _newToken('up');
    final encryptionResponse = encryptionAnswer?.toJson();
    LocalDeviceIdentity? localIdentity;
    if (encryptionResponse != null) {
      localIdentity = _identity ?? await _identityStore.loadOrCreate();
      _identity = localIdentity;
    }
    final answerSignature = encryptionResponse != null && offerSignature != null
        ? await _identityStore.sign(
            transferAnswerAuthMessage(
              offerSignature: offerSignature,
              encryption: encryptionResponse,
            ),
          )
        : null;
    _approvedUploads[token] = _ApprovedUpload(
      fileName: fileName,
      size: size,
      sourceIp: sourceIp,
      expiresAt: DateTime.now().add(_uploadTokenTtl),
      sha256Hex: sha256Hex?.toLowerCase(),
      transferId: transferId,
      resumeOffset: resumeOffset,
      encryptionSession: encryptionAnswer?.session,
    );
    final responsePayload = <String, Object?>{
      'accepted': true,
      'token': token,
      'transferId': transferId,
      'resumeOffset': resumeOffset,
      'resumable': true,
    };
    if (encryptionResponse != null) {
      responsePayload['encryption'] = encryptionResponse;
      responsePayload['identity'] = {
        'deviceId': localIdentity!.deviceId,
        'publicKey': localIdentity.publicKeyBase64,
        'fingerprint': localIdentity.fingerprint,
      };
    }
    if (answerSignature != null) {
      responsePayload['auth'] = {
        'algorithm': 'ed25519',
        'signature': answerSignature,
      };
    }
    request.response.write(jsonEncode(responsePayload));
    await request.response.close();
  }

  Future<void> _handleUpload(HttpRequest request) async {
    final encodedName = request.headers.value('File-Name');
    if (encodedName == null || encodedName.trim().isEmpty) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('Missing File-Name header');
      await request.response.close();
      return;
    }

    final approval = _takeApprovedUpload(request, encodedName);
    if (approval == null) {
      request.response.statusCode = HttpStatus.forbidden;
      request.response.write('Upload was not approved');
      await request.response.close();
      return;
    }

    final fileName = _sanitizeFileName(Uri.decodeComponent(encodedName));
    final workingFile = await _partialFileFor(approval.transferId);
    final currentOffset = await workingFile.exists()
        ? await workingFile.length()
        : 0;
    if (currentOffset != approval.resumeOffset) {
      request.response.statusCode = HttpStatus.conflict;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'success': false,
          'message': 'Resume offset changed',
          'resumeOffset': currentOffset,
        }),
      );
      await request.response.close();
      return;
    }

    final expectedSha256 = approval.sha256Hex;
    final uploadDigest = expectedSha256 == null ? null : Sha256StreamDigest();
    if (uploadDigest != null && approval.resumeOffset > 0) {
      await for (final chunk in workingFile.openRead(
        0,
        approval.resumeOffset,
      )) {
        uploadDigest.add(chunk);
      }
    }

    final sink = workingFile.openWrite(
      mode: approval.resumeOffset == 0 ? FileMode.write : FileMode.append,
    );
    var received = 0;

    try {
      final encryptionSession = approval.encryptionSession;
      if (encryptionSession != null) {
        received = await readEncryptedUpload(
          source: request,
          session: encryptionSession,
          sink: sink,
          onPlainChunk: uploadDigest?.add,
        );
      } else {
        await for (final chunk in request) {
          received += chunk.length;
          uploadDigest?.add(chunk);
          sink.add(chunk);
        }
      }
    } catch (_) {
      await sink.close();
      rethrow;
    }
    await sink.close();

    final totalReceived = approval.resumeOffset + received;
    if (totalReceived != approval.size) {
      request.response.statusCode = HttpStatus.conflict;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'success': false,
          'message': 'Upload incomplete',
          'resumeOffset': totalReceived,
        }),
      );
      await request.response.close();
      return;
    }

    if (expectedSha256 != null && uploadDigest != null) {
      final actualSha256 = uploadDigest.close();
      if (actualSha256.toLowerCase() != expectedSha256) {
        await workingFile.delete().catchError((_) => workingFile);
        throw HttpException(
          'Received checksum mismatch: expected $expectedSha256, got $actualSha256',
        );
      }
    }

    final savedFile = await _publishReceivedFile(
      workingFile: workingFile,
      fileName: fileName,
      size: totalReceived,
    );

    _receivedController.add(
      ReceivedFileInfo(
        fileName: savedFile.fileName,
        size: totalReceived,
        path: savedFile.path,
        sourceIp: approval.sourceIp,
      ),
    );

    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'success': true,
        'fileName': savedFile.fileName,
        'size': totalReceived,
        'path': savedFile.path,
      }),
    );
    await request.response.close();
  }

  _ApprovedUpload? _takeApprovedUpload(
    HttpRequest request,
    String encodedName,
  ) {
    final token = request.headers.value('Transfer-Token');
    if (token == null || token.isEmpty) return null;

    final approval = _approvedUploads.remove(token);
    if (approval == null) return null;
    if (approval.expiresAt.isBefore(DateTime.now())) return null;

    final sourceIp = request.connectionInfo?.remoteAddress.address;
    if (sourceIp != null && approval.sourceIp != sourceIp) return null;

    final fileName = _sanitizeFileName(Uri.decodeComponent(encodedName));
    if (approval.fileName != fileName) return null;

    final transferId = request.headers.value('Transfer-Id');
    if (transferId == null ||
        sanitizeTransferId(transferId) != approval.transferId) {
      return null;
    }

    final uploadOffset = int.tryParse(
      request.headers.value('Transfer-Offset') ?? '',
    );
    if (uploadOffset != approval.resumeOffset) {
      return null;
    }

    final expectedSize = request.headers.value('File-Size');
    if (expectedSize != null && int.tryParse(expectedSize) != approval.size) {
      return null;
    }

    final expectedSha256 = approval.sha256Hex;
    final uploadSha256 = request.headers.value('File-Sha256')?.toLowerCase();
    if (expectedSha256 != null && uploadSha256 != expectedSha256) {
      return null;
    }

    return approval;
  }

  Future<_SavedReceivedFile> _publishReceivedFile({
    required File workingFile,
    required String fileName,
    required int size,
  }) async {
    final customDirectory = await _customReceiveDirectory();
    if (customDirectory != null) {
      final target = await _nonConflictingFile(customDirectory, fileName);
      await _moveFile(workingFile, target);
      return _SavedReceivedFile(
        fileName: target.uri.pathSegments.last,
        path: target.path,
      );
    }

    if (Platform.isAndroid) {
      try {
        final published = await publishFileToDownloads(
          source: workingFile,
          fileName: fileName,
        );
        if (published != null) {
          await workingFile.delete().catchError((_) => workingFile);
          return _SavedReceivedFile(
            fileName: published.fileName,
            path: published.path,
          );
        }
      } catch (_) {
        // If public Downloads publishing fails, keep the received file in the
        // private fallback directory rather than losing a completed transfer.
      }
    }

    final directory = await _preferredVisibleDirectory();
    final target = await _nonConflictingFile(directory, fileName);
    await _moveFile(workingFile, target);
    return _SavedReceivedFile(
      fileName: target.uri.pathSegments.last,
      path: target.path,
    );
  }

  Future<File> _partialFileFor(String transferId) async {
    final directory = await _partialReceiveDirectory();
    return File(
      '${directory.path}${Platform.pathSeparator}${sanitizeTransferId(transferId)}.part',
    );
  }

  Future<int> _resumeOffsetFor({
    required String transferId,
    required int expectedSize,
  }) async {
    final partial = await _partialFileFor(transferId);
    if (!await partial.exists()) return 0;
    final length = await partial.length();
    if (length <= 0 || length >= expectedSize) {
      await partial.delete().catchError((_) => partial);
      return 0;
    }
    return length;
  }

  Future<Directory> _partialReceiveDirectory() async {
    final customDirectory = await _customReceiveDirectory();
    if (customDirectory != null) {
      return _childDirectory(customDirectory, '.airlink-partials');
    }
    if (Platform.isAndroid) {
      return _childDirectory(
        await _fallbackPrivateDirectory(),
        '.airlink-partials',
      );
    }
    return _childDirectory(
      await _preferredVisibleDirectory(),
      '.airlink-partials',
    );
  }

  Future<Directory> _preferredVisibleDirectory() async {
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) {
        final directory = Directory(
          '${downloads.path}${Platform.pathSeparator}AirLink',
        );
        if (!await directory.exists()) {
          await directory.create(recursive: true);
        }
        return directory;
      }
    } catch (_) {
      // Fall through to the private app directory.
    }

    final base = await getApplicationDocumentsDirectory();
    final directory = Directory('${base.path}${Platform.pathSeparator}AirLink');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  Future<Directory?> _customReceiveDirectory() async {
    final path = _customSaveDirectory;
    if (path == null || path.isEmpty) return null;
    try {
      final directory = Directory(path);
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      return directory;
    } catch (_) {
      return null;
    }
  }

  Future<Directory> _fallbackPrivateDirectory() async {
    final base = await getApplicationDocumentsDirectory();
    final directory = Directory('${base.path}${Platform.pathSeparator}AirLink');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  Future<Directory> _childDirectory(Directory parent, String name) async {
    final directory = Directory('${parent.path}${Platform.pathSeparator}$name');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  Future<File> _nonConflictingFile(Directory directory, String fileName) async {
    var candidate = File('${directory.path}${Platform.pathSeparator}$fileName');
    if (!await candidate.exists()) return candidate;

    final dot = fileName.lastIndexOf('.');
    final stem = dot <= 0 ? fileName : fileName.substring(0, dot);
    final ext = dot <= 0 ? '' : fileName.substring(dot);
    var index = 1;
    while (await candidate.exists()) {
      candidate = File(
        '${directory.path}${Platform.pathSeparator}$stem ($index)$ext',
      );
      index++;
    }
    return candidate;
  }

  Future<void> _moveFile(File source, File target) async {
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await source.copy(target.path);
      await source.delete().catchError((_) => source);
    }
  }

  String _sanitizeFileName(String value) {
    final sanitized = value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return sanitized.isEmpty ? 'airlink-file' : sanitized;
  }

  String _transferIdForRequest({
    required Map<String, Object?> payload,
    required String fileName,
    required int size,
    required String? sha256Hex,
  }) {
    final requestedId = payload['transferId']?.toString().trim();
    if (requestedId != null && requestedId.isNotEmpty) {
      return sanitizeTransferId(requestedId);
    }
    if (sha256Hex != null) {
      return buildResumableTransferId(
        fileName: fileName,
        size: size,
        sha256Hex: sha256Hex,
      );
    }
    return sanitizeTransferId('tr-$fileName-$size');
  }

  String _newToken(String prefix) {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    final encoded = base64UrlEncode(bytes).replaceAll('=', '');
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}-$encoded';
  }

  static String? _normalizeDeviceName(String? value) {
    final name = value?.trim();
    if (name == null || name.isEmpty) return null;
    return name;
  }

  static String? _normalizePath(String? value) {
    final path = value?.trim();
    if (path == null || path.isEmpty) return null;
    return path;
  }
}

class _PeerIdentity {
  const _PeerIdentity({
    required this.deviceId,
    required this.deviceName,
    required this.publicKeyBase64,
    required this.fingerprint,
  });

  final String deviceId;
  final String? deviceName;
  final String publicKeyBase64;
  final String fingerprint;
}

_PeerIdentity? _parseIdentity(Object? value) {
  if (value is! Map) return null;
  final publicKey = value['publicKey']?.toString().trim();
  final fingerprint = normalizeFingerprint(
    value['fingerprint']?.toString() ?? '',
  );
  if (publicKey == null || publicKey.isEmpty || fingerprint.isEmpty) {
    return null;
  }
  return _PeerIdentity(
    deviceId: value['deviceId']?.toString() ?? '',
    deviceName: value['deviceName']?.toString(),
    publicKeyBase64: publicKey,
    fingerprint: fingerprint,
  );
}

String? _signatureFromAuth(Object? auth) {
  if (auth is! Map) return null;
  if (auth['algorithm'] != 'ed25519') return null;
  final signature = auth['signature']?.toString().trim();
  return signature == null || signature.isEmpty ? null : signature;
}

class _SavedReceivedFile {
  const _SavedReceivedFile({required this.fileName, required this.path});

  final String fileName;
  final String path;
}

class _ApprovedUpload {
  const _ApprovedUpload({
    required this.fileName,
    required this.size,
    required this.sourceIp,
    required this.expiresAt,
    required this.sha256Hex,
    required this.transferId,
    required this.resumeOffset,
    this.encryptionSession,
  });

  final String fileName;
  final int size;
  final String sourceIp;
  final DateTime expiresAt;
  final String? sha256Hex;
  final String transferId;
  final int resumeOffset;
  final TransferEncryptionSession? encryptionSession;
}
