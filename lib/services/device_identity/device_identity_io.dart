import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';

final _ed25519 = Ed25519();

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

  Map<String, Object?> toJson() {
    return {
      'deviceId': deviceId,
      'deviceName': deviceName,
      'publicKey': publicKeyBase64,
      'fingerprint': fingerprint,
      'trustedAt': trustedAt.toIso8601String(),
      if (lastIp != null && lastIp!.trim().isNotEmpty) 'lastIp': lastIp,
    };
  }

  factory TrustedDeviceIdentity.fromJson(Map<String, Object?> json) {
    return TrustedDeviceIdentity(
      deviceId: json['deviceId']?.toString() ?? '',
      deviceName: json['deviceName']?.toString() ?? '未知设备',
      publicKeyBase64: json['publicKey']?.toString() ?? '',
      fingerprint: normalizeFingerprint(json['fingerprint']?.toString() ?? ''),
      trustedAt:
          DateTime.tryParse(json['trustedAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      lastIp: json['lastIp']?.toString(),
    );
  }
}

class DeviceIdentityStore {
  DeviceIdentityStore() : _directoryOverride = null;

  DeviceIdentityStore.forDirectory(Directory directory)
    : _directoryOverride = directory;

  final Directory? _directoryOverride;

  Future<LocalDeviceIdentity> loadOrCreate() async {
    final keyPair = await _loadOrCreateKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    return _identityFromPublicKey(publicKey.bytes);
  }

  Future<String> sign(List<int> message) async {
    final keyPair = await _loadOrCreateKeyPair();
    final signature = await _ed25519.sign(message, keyPair: keyPair);
    return base64Encode(signature.bytes);
  }

  Future<bool> verify({
    required List<int> message,
    required String signatureBase64,
    required String publicKeyBase64,
  }) async {
    try {
      final publicKey = SimplePublicKey(
        base64Decode(publicKeyBase64),
        type: KeyPairType.ed25519,
      );
      final signature = Signature(
        base64Decode(signatureBase64),
        publicKey: publicKey,
      );
      return _ed25519.verify(message, signature: signature);
    } catch (_) {
      return false;
    }
  }

  Future<List<TrustedDeviceIdentity>> loadTrustedDevices() async {
    final file = await _trustedDevicesFile();
    if (!await file.exists()) return const [];

    final content = await file.readAsString();
    if (content.trim().isEmpty) return const [];

    final decoded = jsonDecode(content);
    if (decoded is! List) return const [];

    return decoded
        .whereType<Map>()
        .map((item) {
          return TrustedDeviceIdentity.fromJson(
            Map<String, Object?>.from(item),
          );
        })
        .where((item) {
          return item.deviceId.isNotEmpty &&
              item.publicKeyBase64.isNotEmpty &&
              item.fingerprint.isNotEmpty;
        })
        .toList();
  }

  Future<void> trustDevice(TrustedDeviceIdentity device) async {
    final trusted = await loadTrustedDevices();
    final normalizedFingerprint = normalizeFingerprint(device.fingerprint);
    final next = TrustedDeviceIdentity(
      deviceId: device.deviceId,
      deviceName: device.deviceName,
      publicKeyBase64: device.publicKeyBase64,
      fingerprint: normalizedFingerprint,
      trustedAt: device.trustedAt,
      lastIp: device.lastIp,
    );
    final updated = [
      next,
      for (final existing in trusted)
        if (existing.publicKeyBase64 != next.publicKeyBase64 &&
            normalizeFingerprint(existing.fingerprint) != normalizedFingerprint)
          existing,
    ];
    await _writeTrustedDevices(updated);
  }

  Future<void> untrustDevice(String publicKeyOrFingerprint) async {
    final value = publicKeyOrFingerprint.trim();
    if (value.isEmpty) return;
    final normalizedFingerprint = normalizeFingerprint(value);
    final trusted = await loadTrustedDevices();
    final updated = [
      for (final existing in trusted)
        if (existing.publicKeyBase64 != value &&
            normalizeFingerprint(existing.fingerprint) != normalizedFingerprint)
          existing,
    ];
    await _writeTrustedDevices(updated);
  }

  Future<SimpleKeyPair> _loadOrCreateKeyPair() async {
    final file = await _identityFile();
    if (await file.exists()) {
      final content = await file.readAsString();
      if (content.trim().isNotEmpty) {
        final decoded = jsonDecode(content);
        if (decoded is Map) {
          final privateKey = decoded['privateKey']?.toString();
          final publicKey = decoded['publicKey']?.toString();
          if (privateKey != null && publicKey != null) {
            return SimpleKeyPairData(
              base64Decode(privateKey),
              publicKey: SimplePublicKey(
                base64Decode(publicKey),
                type: KeyPairType.ed25519,
              ),
              type: KeyPairType.ed25519,
            );
          }
        }
      }
    }

    final keyPair = await _ed25519.newKeyPair();
    await _saveKeyPair(file, keyPair);
    return keyPair;
  }

  Future<void> _saveKeyPair(File file, SimpleKeyPair keyPair) async {
    final directory = file.parent;
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final publicKey = await keyPair.extractPublicKey();
    final privateKey = await keyPair.extractPrivateKeyBytes();
    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString(
      encoder.convert({
        'algorithm': 'ed25519',
        'privateKey': base64Encode(privateKey),
        'publicKey': base64Encode(publicKey.bytes),
      }),
    );
  }

  Future<void> _writeTrustedDevices(List<TrustedDeviceIdentity> devices) async {
    final file = await _trustedDevicesFile();
    final directory = file.parent;
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString(
      encoder.convert(devices.map((item) => item.toJson()).toList()),
    );
  }

  Future<File> _identityFile() async {
    final directory = await _baseDirectory();
    return File(
      '${directory.path}${Platform.pathSeparator}device_identity.json',
    );
  }

  Future<File> _trustedDevicesFile() async {
    final directory = await _baseDirectory();
    return File(
      '${directory.path}${Platform.pathSeparator}trusted_devices.json',
    );
  }

  Future<Directory> _baseDirectory() async {
    final override = _directoryOverride;
    if (override != null) return override;
    return getApplicationDocumentsDirectory();
  }
}

LocalDeviceIdentity _identityFromPublicKey(List<int> publicKeyBytes) {
  final publicKeyBase64 = base64Encode(publicKeyBytes);
  final fingerprint = fingerprintForPublicKey(publicKeyBase64);
  return LocalDeviceIdentity(
    deviceId: 'airlink-${fingerprint.replaceAll(' ', '').toLowerCase()}',
    publicKeyBase64: publicKeyBase64,
    fingerprint: fingerprint,
  );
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
