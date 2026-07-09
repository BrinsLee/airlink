import 'selected_transfer_file.dart';

class FileTransferService {
  Future<SelectedTransferFile?> pickFile() async => null;

  Future<List<SelectedTransferFile>> pickFiles() async => const [];

  Future<void> sendFile({
    required SelectedTransferFile file,
    required String targetIp,
    required int targetPort,
    required bool encrypted,
    String? targetIdentityPublicKey,
    String? targetIdentityFingerprint,
    required void Function(TransferProgress progress) onProgress,
  }) async {
    throw UnsupportedError('当前平台暂不支持文件直传');
  }
}
