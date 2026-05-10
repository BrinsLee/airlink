import 'dart:async';

import 'discovered_device.dart';

class DeviceDiscoveryService {
  final _controller = StreamController<DiscoveredDevice>.broadcast();

  Stream<DiscoveredDevice> get devices => _controller.stream;

  Future<DiscoverySnapshot> start() async {
    return const DiscoverySnapshot(
      localDeviceId: 'web-preview',
      localDeviceName: 'AirLink Web',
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
