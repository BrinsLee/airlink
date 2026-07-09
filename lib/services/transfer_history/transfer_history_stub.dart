enum TransferHistoryDirection { send, receive }

enum TransferHistoryStatus { completed, failed }

class TransferHistoryRecord {
  const TransferHistoryRecord({
    required this.id,
    required this.fileName,
    required this.peer,
    required this.direction,
    required this.status,
    required this.transferredBytes,
    required this.totalBytes,
    required this.updatedAt,
    this.error,
  });

  final String id;
  final String fileName;
  final String peer;
  final TransferHistoryDirection direction;
  final TransferHistoryStatus status;
  final int transferredBytes;
  final int totalBytes;
  final DateTime updatedAt;
  final String? error;
}

class TransferHistoryStore {
  Future<List<TransferHistoryRecord>> load() async => const [];

  Future<void> add(TransferHistoryRecord record) async {}

  Future<void> save(List<TransferHistoryRecord> records) async {}

  Future<void> clear() async {}
}
