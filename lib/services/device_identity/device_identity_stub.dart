import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

class LocalDeviceIdentity {
  const LocalDeviceIdentity({
    required this.deviceId,
    required this.publicKeyBase64,
    required this.fingerprint,
  });

  final String deviceId;
  final String publicKeyBase64;
  final String fingerprint;
}

class TrustedDeviceIdentity {
  const TrustedDeviceIdentity({
    required this.deviceId,
    required this.deviceName,
    required this.publicKeyBase64,
    required this.fingerprint,
    required this.trustedAt,
    this.lastIp,
  });

  final String deviceId;
  final String deviceName;
  final String publicKeyBase64;
  final String fingerprint;
  final DateTime trustedAt;
  final String? lastIp;
}

class DeviceIdentityStore {
  Future<LocalDeviceIdentity> loadOrCreate() async {
    return const LocalDeviceIdentity(
      deviceId: 'web-preview',
      publicKeyBase64: '',
      fingerprint: '',
    );
  }

  Future<String> sign(List<int> message) async => '';

  Future<bool> verify({
    required List<int> message,
    required String signatureBase64,
    required String publicKeyBase64,
  }) async {
    return false;
  }

  Future<List<TrustedDeviceIdentity>> loadTrustedDevices() async => const [];

  Future<void> trustDevice(TrustedDeviceIdentity device) async {}

  Future<void> untrustDevice(String publicKeyOrFingerprint) async {}
}

String fingerprintForPublicKey(String publicKeyBase64) {
  final bytes = base64Decode(publicKeyBase64);
  final digest = crypto.sha256.convert(bytes).bytes;
  return _formatFingerprint(digest);
}

String normalizeFingerprint(String value) {
  final normalized = value
      .replaceAll(RegExp(r'[^0-9a-fA-F]'), '')
      .toUpperCase();
  if (normalized.isEmpty) return '';
  final groups = <String>[];
  for (var offset = 0; offset < normalized.length; offset += 4) {
    final end = (offset + 4).clamp(0, normalized.length);
    groups.add(normalized.substring(offset, end));
  }
  return groups.join(' ');
}

String _formatFingerprint(List<int> bytes) {
  final hex = bytes
      .take(16)
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
  return normalizeFingerprint(hex);
}
