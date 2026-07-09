import 'package:airlink/services/device_discovery/discovered_device.dart';
import 'package:airlink/services/device_discovery/mdns_discovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('encodes and extracts AirLink mDNS device identity', () {
    const snapshot = DiscoverySnapshot(
      localDeviceId: 'airlink-peer',
      localDeviceName: '书房 Mac',
      localDeviceType: DiscoveredDeviceType.macos,
      localIp: '192.168.1.23',
      networkLabel: '192.168.1.0/24',
      supported: true,
      identityPublicKey: 'peer-public-key',
      identityFingerprint: 'ABCD 1234',
    );

    final packet = buildAirLinkMdnsResponse(snapshot);
    final devices = extractAirLinkMdnsDevices(packet, '192.168.1.99');

    expect(devices, hasLength(1));
    expect(devices.single.deviceId, 'airlink-peer');
    expect(devices.single.deviceName, '书房 Mac');
    expect(devices.single.deviceType, DiscoveredDeviceType.macos);
    expect(devices.single.ip, '192.168.1.23');
    expect(devices.single.port, 53318);
    expect(devices.single.identityPublicKey, 'peer-public-key');
    expect(devices.single.identityFingerprint, 'ABCD 1234');
  });

  test('ignores local mDNS device id', () {
    const snapshot = DiscoverySnapshot(
      localDeviceId: 'airlink-local',
      localDeviceName: '本机 Mac',
      localDeviceType: DiscoveredDeviceType.macos,
      localIp: '192.168.1.24',
      networkLabel: '192.168.1.0/24',
      supported: true,
    );

    final packet = buildAirLinkMdnsResponse(snapshot);
    final devices = extractAirLinkMdnsDevices(
      packet,
      '192.168.1.24',
      localDeviceId: 'airlink-local',
    );

    expect(devices, isEmpty);
  });

  test('ignores mDNS records without AirLink app marker', () {
    const snapshot = DiscoverySnapshot(
      localDeviceId: 'airlink-peer',
      localDeviceName: '书房 Mac',
      localDeviceType: DiscoveredDeviceType.macos,
      localIp: '192.168.1.23',
      networkLabel: '192.168.1.0/24',
      supported: true,
    );

    final packet = buildAirLinkMdnsResponse(snapshot, includeAppMarker: false);
    final devices = extractAirLinkMdnsDevices(packet, '192.168.1.99');

    expect(devices, isEmpty);
  });
}
