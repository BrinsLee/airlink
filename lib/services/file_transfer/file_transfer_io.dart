import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'selected_transfer_file.dart';

class FileTransferService {
  Future<SelectedTransferFile?> pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      withData: false,
      withReadStream: false,
    );
    final file = result?.files.single;
    final path = file?.path;
    if (file == null || path == null || path.isEmpty) return null;

    return SelectedTransferFile(name: file.name, path: path, size: file.size);
  }

  Future<void> sendFile({
    required SelectedTransferFile file,
    required String targetIp,
    required int targetPort,
    required void Function(TransferProgress progress) onProgress,
  }) async {
    final source = File(file.path);
    final total = await source.length();
    final client = HttpClient();
    final stopwatch = Stopwatch()..start();

    try {
      final token = await _requestTransferApproval(
        client: client,
        file: file,
        total: total,
        targetIp: targetIp,
        targetPort: targetPort,
      );
      final request = await client.postUrl(
        Uri.parse('http://$targetIp:$targetPort/api/transfer/upload'),
      );
      request.headers
        ..contentType = ContentType.binary
        ..set('File-Name', Uri.encodeComponent(file.name))
        ..set('File-Size', total.toString())
        ..set('Transfer-Token', token);
      request.contentLength = total;

      var sent = 0;
      await for (final chunk in source.openRead()) {
        request.add(chunk);
        sent += chunk.length;
        final seconds = stopwatch.elapsedMilliseconds / 1000;
        onProgress(
          TransferProgress(
            sentBytes: sent,
            totalBytes: total,
            speedBytesPerSecond: seconds <= 0 ? 0 : sent / seconds,
          ),
        );
      }

      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = await response.transform(systemEncoding.decoder).join();
        throw HttpException(
          '上传失败：HTTP ${response.statusCode} ${message.trim()}',
          uri: request.uri,
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _requestTransferApproval({
    required HttpClient client,
    required SelectedTransferFile file,
    required int total,
    required String targetIp,
    required int targetPort,
  }) async {
    final request = await client.postUrl(
      Uri.parse('http://$targetIp:$targetPort/api/transfer/request'),
    );
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode({'fileName': file.name, 'size': total}));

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
    return token;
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
