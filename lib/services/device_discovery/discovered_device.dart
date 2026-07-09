enum DiscoveredDeviceType { android, ios, macos, windows, linux, web, unknown }

class DiscoveredDevice {
  const DiscoveredDevice({
    required this.deviceId,
    required this.deviceName,
    required this.deviceType,
    required this.ip,
    required this.port,
    required this.lastSeen,
    this.identityPublicKey,
    this.identityFingerprint,
    this.trusted = false,
    this.manual = false,
  });

  final String deviceId;
  final String deviceName;
  final DiscoveredDeviceType deviceType;
  final String ip;
  final int port;
  final DateTime lastSeen;
  final String? identityPublicKey;
  final String? identityFingerprint;
  final bool trusted;
  final bool manual;

  bool get isOnline => DateTime.now().difference(lastSeen).inSeconds < 15;

  DiscoveredDevice copyWith({
    String? deviceId,
    String? deviceName,
    DiscoveredDeviceType? deviceType,
    String? ip,
    int? port,
    DateTime? lastSeen,
    String? identityPublicKey,
    String? identityFingerprint,
    bool? trusted,
    bool? manual,
  }) {
    return DiscoveredDevice(
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      deviceType: deviceType ?? this.deviceType,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      lastSeen: lastSeen ?? this.lastSeen,
      identityPublicKey: identityPublicKey ?? this.identityPublicKey,
      identityFingerprint: identityFingerprint ?? this.identityFingerprint,
      trusted: trusted ?? this.trusted,
      manual: manual ?? this.manual,
    );
  }
}

class DiscoverySnapshot {
  const DiscoverySnapshot({
    required this.localDeviceId,
    required this.localDeviceName,
    required this.localDeviceType,
    required this.localIp,
    required this.networkLabel,
    required this.supported,
    this.identityPublicKey,
    this.identityFingerprint,
  });

  final String localDeviceId;
  final String localDeviceName;
  final DiscoveredDeviceType localDeviceType;
  final String localIp;
  final String networkLabel;
  final bool supported;
  final String? identityPublicKey;
  final String? identityFingerprint;
}
