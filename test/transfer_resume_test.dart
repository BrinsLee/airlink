import 'dart:convert';
import 'dart:io';

import 'package:airlink/services/file_transfer/file_transfer.dart';
import 'package:airlink/services/file_transfer/resumable_transfer.dart';
import 'package:airlink/services/file_transfer/selected_transfer_file.dart';
import 'package:airlink/services/local_server/local_transfer_server.dart';
import 'package:airlink/services/transfer_integrity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resumes a partially received plain upload', () async {
    final tempDir = await Directory.systemTemp.createTemp('airlink_resume_');
    final source = File('${tempDir.path}${Platform.pathSeparator}payload.bin');
    final payload = List<int>.generate(4096, (index) => index % 251);
    await source.writeAsBytes(payload);

    final server = LocalTransferServer(saveDirectory: tempDir.path);
    final approvals = server.incomingRequests.listen((request) {
      server.respondToRequest(request.id, accepted: true);
    });

    try {
      await server.start(port: 0);
      final port = server.boundPort;
      expect(port, isNotNull);

      final sha256Hex = await sha256HexForFile(source);
      final transferId = buildResumableTransferId(
        fileName: 'payload.bin',
        size: payload.length,
        sha256Hex: sha256Hex,
      );

      await _uploadPrefix(
        port: port!,
        transferId: transferId,
        fileName: 'payload.bin',
        fileSize: payload.length,
        sha256Hex: sha256Hex,
        bytes: payload.sublist(0, 1536),
      );

      final progress = <TransferProgress>[];
      await FileTransferService().sendFile(
        file: SelectedTransferFile(
          name: 'payload.bin',
          path: source.path,
          size: payload.length,
        ),
        targetIp: '127.0.0.1',
        targetPort: port,
        encrypted: false,
        onProgress: progress.add,
      );

      final received = File(
        '${tempDir.path}${Platform.pathSeparator}payload (1).bin',
      );
      expect(await received.exists(), isTrue);
      expect(await received.readAsBytes(), payload);
      expect(progress.first.sentBytes, 1536);
      expect(progress.last.sentBytes, payload.length);
    } finally {
      await approvals.cancel();
      await server.dispose();
      await tempDir.delete(recursive: true);
    }
  });
}

Future<void> _uploadPrefix({
  required int port,
  required String transferId,
  required String fileName,
  required int fileSize,
  required String sha256Hex,
  required List<int> bytes,
}) async {
  final client = HttpClient();
  try {
    final approvalRequest = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/transfer/request'),
    );
    approvalRequest.headers.contentType = ContentType.json;
    approvalRequest.write(
      jsonEncode({
        'fileName': fileName,
        'size': fileSize,
        'sha256': sha256Hex,
        'encrypted': false,
        'transferId': transferId,
        'resumable': true,
      }),
    );

    final approvalResponse = await approvalRequest.close();
    final approvalBody = await approvalResponse.transform(utf8.decoder).join();
    expect(approvalResponse.statusCode, HttpStatus.ok);
    final approval = jsonDecode(approvalBody) as Map<String, Object?>;
    expect(approval['resumeOffset'], 0);
    final token = approval['token'] as String;

    final uploadRequest = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/transfer/upload'),
    );
    uploadRequest.headers
      ..contentType = ContentType.binary
      ..set('File-Name', Uri.encodeComponent(fileName))
      ..set('File-Size', fileSize.toString())
      ..set('File-Sha256', sha256Hex)
      ..set('Transfer-Id', transferId)
      ..set('Transfer-Offset', '0')
      ..set('Transfer-Token', token)
      ..set('Transfer-Encrypted', 'none');
    uploadRequest.contentLength = bytes.length;
    uploadRequest.add(bytes);

    final uploadResponse = await uploadRequest.close();
    final uploadBody = await uploadResponse.transform(utf8.decoder).join();
    expect(uploadResponse.statusCode, HttpStatus.conflict);
    final uploadResult = jsonDecode(uploadBody) as Map<String, Object?>;
    expect(uploadResult['resumeOffset'], bytes.length);
  } finally {
    client.close(force: true);
  }
}
