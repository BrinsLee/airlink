import 'dart:io';

import 'package:flutter/services.dart';

const _downloadsChannel = MethodChannel('airlink/downloads');

class PublishedDownloadFile {
  const PublishedDownloadFile({
    required this.fileName,
    required this.path,
    this.uri,
  });

  final String fileName;
  final String path;
  final String? uri;
}

Future<PublishedDownloadFile?> publishFileToDownloads({
  required File source,
  required String fileName,
}) async {
  if (!Platform.isAndroid) return null;

  final result = await _downloadsChannel.invokeMapMethod<String, Object?>(
    'publishFile',
    {'sourcePath': source.path, 'fileName': fileName},
  );
  if (result == null) return null;

  final publishedName = result['fileName']?.toString().trim();
  final path = result['path']?.toString().trim();
  if (publishedName == null ||
      publishedName.isEmpty ||
      path == null ||
      path.isEmpty) {
    return null;
  }

  return PublishedDownloadFile(
    fileName: publishedName,
    path: path,
    uri: result['uri']?.toString(),
  );
}
