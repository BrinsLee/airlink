import '../device_identity/device_identity.dart';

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
  LocalTransferServer({String? deviceName, String? saveDirectory});

  Stream<ReceivedFileInfo> get receivedFiles => const Stream.empty();
  Stream<IncomingTransferRequest> get incomingRequests => const Stream.empty();
  int? get boundPort => null;

  void updateDeviceName(String? deviceName) {}

  void updateSaveDirectory(String? saveDirectory) {}

  void updateIdentity(LocalDeviceIdentity? identity) {}

  Future<void> start({int port = 53318}) async {}

  Future<void> dispose() async {}

  void respondToRequest(String requestId, {required bool accepted}) {}
}
