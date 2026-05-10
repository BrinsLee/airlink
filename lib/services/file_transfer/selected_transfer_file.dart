class SelectedTransferFile {
  const SelectedTransferFile({
    required this.name,
    required this.path,
    required this.size,
  });

  final String name;
  final String path;
  final int size;

  String get displaySize => formatBytes(size);
}

class TransferProgress {
  const TransferProgress({
    required this.sentBytes,
    required this.totalBytes,
    required this.speedBytesPerSecond,
  });

  final int sentBytes;
  final int totalBytes;
  final double speedBytesPerSecond;

  double get fraction {
    if (totalBytes <= 0) return 0;
    return (sentBytes / totalBytes).clamp(0, 1);
  }

  int get percent => (fraction * 100).round();

  String get sentLabel => formatBytes(sentBytes);
  String get totalLabel => formatBytes(totalBytes);
  String get speedLabel => '${formatBytes(speedBytesPerSecond.round())}/s';
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(1)} GB';
}
