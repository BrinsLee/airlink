import 'dart:async';

import '../device_identity/device_identity.dart';
import 'discovered_device.dart';

class DeviceDiscoveryService {
  DeviceDiscoveryService({String? deviceName})
    : _deviceName = deviceName?.trim();

  final _controller = StreamController<DiscoveredDevice>.broadcast();
  final String? _deviceName;

  Stream<DiscoveredDevice> get devices => _controller.stream;

  void updateDeviceName(String? deviceName) {}

  void updateIdentity(LocalDeviceIdentity? identity) {}

  Future<DiscoverySnapshot> start() async {
    return DiscoverySnapshot(
      localDeviceId: 'web-preview',
      localDeviceName: _deviceName == null || _deviceName.isEmpty
          ? 'AirLink Web'
          : _deviceName,
      localDeviceType: DiscoveredDeviceType.web,
      localIp: '127.0.0.1',
      networkLabel: 'Web preview',
      supported: false,
    );
  }

  Future<DiscoverySnapshot> refresh() => start();

  Future<void> announceNow() async {}

  Future<void> dispose() async {
    await _controller.close();
  }
}
