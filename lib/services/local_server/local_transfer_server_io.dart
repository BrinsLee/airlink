import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../transfer_encryption.dart';

const _downloadsChannel = MethodChannel('airlink/downloads');

const _transferRequestTimeout = Duration(seconds: 45);
const _uploadTokenTtl = Duration(minutes: 5);

class ReceivedFileInfo {
  const ReceivedFileInfo({
    required this.fileName,
    required this.size,
    required this.path,
  });

  final String fileName;
  final int size;
  final String path;
}

class IncomingTransferRequest {
  const IncomingTransferRequest({
    required this.id,
    required this.fileName,
    required this.size,
    required this.sourceIp,
    required this.createdAt,
    required this.encrypted,
  });

  final String id;
  final String fileName;
  final int size;
  final String sourceIp;
  final DateTime createdAt;
  final bool encrypted;
}

class LocalTransferServer {
  HttpServer? _server;
  final _receivedController = StreamController<ReceivedFileInfo>.broadcast();
  final _requestController =
      StreamController<IncomingTransferRequest>.broadcast();
  final _pendingRequests = <String, Completer<bool>>{};
  final _approvedUploads = <String, _ApprovedUpload>{};
  final _random = Random.secure();

  Stream<ReceivedFileInfo> get receivedFiles => _receivedController.stream;
  Stream<IncomingTransferRequest> get incomingRequests =>
      _requestController.stream;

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
    final response = {
      'deviceName': Platform.localHostname,
      'deviceType': Platform.operatingSystem,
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

    TransferEncryptionAnswer? encryptionAnswer;
    if (encrypted) {
      try {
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
    _approvedUploads[token] = _ApprovedUpload(
      fileName: fileName,
      size: size,
      sourceIp: sourceIp,
      expiresAt: DateTime.now().add(_uploadTokenTtl),
      encryptionSession: encryptionAnswer?.session,
    );
    request.response.write(
      jsonEncode({
        'accepted': true,
        'token': token,
        if (encryptionAnswer != null) 'encryption': encryptionAnswer.toJson(),
      }),
    );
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
    final workingFile = await _createWorkingFile(fileName);
    final sink = workingFile.openWrite();
    var received = 0;

    try {
      final encryptionSession = approval.encryptionSession;
      if (encryptionSession != null) {
        received = await readEncryptedUpload(
          source: request,
          session: encryptionSession,
          sink: sink,
        );
      } else {
        await for (final chunk in request) {
          received += chunk.length;
          sink.add(chunk);
        }
      }
    } catch (_) {
      await sink.close();
      await workingFile.delete().catchError((_) => workingFile);
      rethrow;
    }
    await sink.close();

    if (received != approval.size) {
      await workingFile.delete().catchError((_) => workingFile);
      throw HttpException(
        'Received size mismatch: expected ${approval.size}, got $received',
      );
    }

    final savedFile = await _publishReceivedFile(
      workingFile: workingFile,
      fileName: fileName,
      size: received,
    );

    _receivedController.add(
      ReceivedFileInfo(
        fileName: savedFile.fileName,
        size: received,
        path: savedFile.path,
      ),
    );

    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'success': true,
        'fileName': savedFile.fileName,
        'size': received,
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

    final expectedSize = request.headers.value('File-Size');
    if (expectedSize != null && int.tryParse(expectedSize) != approval.size) {
      return null;
    }

    return approval;
  }

  Future<File> _createWorkingFile(String fileName) async {
    if (Platform.isAndroid) {
      final directory = await _temporaryReceiveDirectory();
      return _nonConflictingFile(directory, fileName);
    }

    final directory = await _preferredVisibleDirectory();
    return _nonConflictingFile(directory, fileName);
  }

  Future<_SavedReceivedFile> _publishReceivedFile({
    required File workingFile,
    required String fileName,
    required int size,
  }) async {
    if (Platform.isAndroid) {
      try {
        final result = await _downloadsChannel
            .invokeMapMethod<String, Object?>('saveToDownloads', {
              'sourcePath': workingFile.path,
              'fileName': fileName,
              'mimeType': _guessMimeType(fileName),
            });
        if (result != null) {
          await workingFile.delete().catchError((_) => workingFile);
          return _SavedReceivedFile(
            fileName: result['fileName'] as String? ?? fileName,
            path: result['path'] as String? ?? 'Download/AirLink/$fileName',
          );
        }
      } catch (_) {
        final fallback = await _fallbackPrivateFile(fileName);
        await workingFile.copy(fallback.path);
        await workingFile.delete().catchError((_) => workingFile);
        return _SavedReceivedFile(
          fileName: fallback.uri.pathSegments.last,
          path: fallback.path,
        );
      }
    }

    return _SavedReceivedFile(
      fileName: workingFile.uri.pathSegments.last,
      path: workingFile.path,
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

  Future<Directory> _temporaryReceiveDirectory() async {
    final base = await getTemporaryDirectory();
    final directory = Directory(
      '${base.path}${Platform.pathSeparator}AirLinkReceiving',
    );
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  Future<File> _fallbackPrivateFile(String fileName) async {
    final base = await getApplicationDocumentsDirectory();
    final directory = Directory('${base.path}${Platform.pathSeparator}AirLink');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return _nonConflictingFile(directory, fileName);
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

  String _sanitizeFileName(String value) {
    final sanitized = value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return sanitized.isEmpty ? 'airlink-file' : sanitized;
  }

  String _guessMimeType(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.zip')) return 'application/zip';
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.txt')) return 'text/plain';
    return 'application/octet-stream';
  }

  String _newToken(String prefix) {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    final encoded = base64UrlEncode(bytes).replaceAll('=', '');
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}-$encoded';
  }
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
    this.encryptionSession,
  });

  final String fileName;
  final int size;
  final String sourceIp;
  final DateTime expiresAt;
  final TransferEncryptionSession? encryptionSession;
}
