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
  Stream<ReceivedFileInfo> get receivedFiles => const Stream.empty();
  Stream<IncomingTransferRequest> get incomingRequests => const Stream.empty();

  Future<void> start({int port = 53318}) async {}

  Future<void> dispose() async {}

  void respondToRequest(String requestId, {required bool accepted}) {}
}
