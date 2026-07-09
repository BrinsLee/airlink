import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../device_identity/device_identity.dart';
import 'discovered_device.dart';
import 'mdns_discovery.dart';

class _NetworkCandidate {
  const _NetworkCandidate({required this.interfaceName, required this.address});

  final String interfaceName;
  final String address;
}

class DeviceDiscoveryService {
  static const discoveryPort = 53317;
  static const serverPort = 53318;
  static const _appId = 'airlink';
  static const _networkChannel = MethodChannel('airlink/network');

  DeviceDiscoveryService({String? deviceName}) {
    _deviceNameOverride = _normalizeDeviceName(deviceName);
  }

  final _controller = StreamController<DiscoveredDevice>.broadcast();
  final _deviceId =
      'airlink-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
  String? _deviceNameOverride;
  LocalDeviceIdentity? _identity;

  RawDatagramSocket? _sender;
  RawDatagramSocket? _receiver;
  Timer? _timer;
  Timer? _scanTimer;
  final _mdns = MdnsDiscoveryService();
  StreamSubscription<DiscoveredDevice>? _mdnsSubscription;
  DiscoverySnapshot? _snapshot;
  bool _networkDiscoveryLockHeld = false;

  Stream<DiscoveredDevice> get devices => _controller.stream;

  void updateDeviceName(String? deviceName) {
    final normalized = _normalizeDeviceName(deviceName);
    _deviceNameOverride = normalized;
    final snapshot = _snapshot;
    if (snapshot != null) {
      _snapshot = DiscoverySnapshot(
        localDeviceId: snapshot.localDeviceId,
        localDeviceName: normalized ?? snapshot.localDeviceName,
        localDeviceType: snapshot.localDeviceType,
        localIp: snapshot.localIp,
        networkLabel: snapshot.networkLabel,
        supported: snapshot.supported,
        identityPublicKey: snapshot.identityPublicKey,
        identityFingerprint: snapshot.identityFingerprint,
      );
      _mdns.updateSnapshot(_snapshot!);
    }
  }

  void updateIdentity(LocalDeviceIdentity? identity) {
    _identity = identity;
    final snapshot = _snapshot;
    if (snapshot != null) {
      _snapshot = DiscoverySnapshot(
        localDeviceId: identity?.deviceId ?? snapshot.localDeviceId,
        localDeviceName: snapshot.localDeviceName,
        localDeviceType: snapshot.localDeviceType,
        localIp: snapshot.localIp,
        networkLabel: snapshot.networkLabel,
        supported: snapshot.supported,
        identityPublicKey: identity?.publicKeyBase64,
        identityFingerprint: identity?.fingerprint,
      );
      _mdns.updateSnapshot(_snapshot!);
    }
  }

  Future<DiscoverySnapshot> start() async {
    _snapshot = await _buildSnapshot();
    await _acquireNetworkDiscoveryLock();
    await _openSockets();
    unawaited(_startMdns(_snapshot!));
    await announceNow();
    unawaited(_scanSubnet(_snapshot!));
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => announceNow());
    _scanTimer?.cancel();
    _scanTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _scanSubnet(_snapshot!),
    );
    return _snapshot!;
  }

  Future<DiscoverySnapshot> refresh() async {
    _snapshot = await _buildSnapshot();
    _mdns.updateSnapshot(_snapshot!);
    unawaited(_mdns.queryNow());
    unawaited(_mdns.announceNow());
    await announceNow();
    unawaited(_scanSubnet(_snapshot!));
    return _snapshot!;
  }

  Future<void> announceNow() async {
    final snapshot = _snapshot ?? await _buildSnapshot();
    _snapshot = snapshot;

    final payload = jsonEncode({
      'type': 'device_announce',
      'appId': _appId,
      'protocolVersion': 1,
      'deviceId': snapshot.localDeviceId,
      'deviceName': snapshot.localDeviceName,
      'deviceType': _deviceTypeToWire(snapshot.localDeviceType),
      if (snapshot.identityPublicKey != null)
        'identityPublicKey': snapshot.identityPublicKey,
      if (snapshot.identityFingerprint != null)
        'identityFingerprint': snapshot.identityFingerprint,
      'port': serverPort,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    final data = utf8.encode(payload);
    _sender?.send(data, InternetAddress('255.255.255.255'), discoveryPort);

    final subnet = _subnetBroadcast(snapshot.localIp);
    if (subnet != null) {
      _sender?.send(data, InternetAddress(subnet), discoveryPort);
    }
  }

  Future<void> dispose() async {
    _timer?.cancel();
    _scanTimer?.cancel();
    await _mdnsSubscription?.cancel();
    await _mdns.dispose();
    _sender?.close();
    _receiver?.close();
    await _releaseNetworkDiscoveryLock();
    await _controller.close();
  }

  Future<void> _openSockets() async {
    _sender ??= await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    _sender?.broadcastEnabled = true;

    if (_receiver != null) return;

    _receiver = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: true,
    );
    _receiver?.listen((event) {
      if (event != RawSocketEvent.read) return;
      final datagram = _receiver?.receive();
      if (datagram == null) return;
      _handleDatagram(datagram);
    });
  }

  Future<void> _startMdns(DiscoverySnapshot snapshot) async {
    _mdnsSubscription ??= _mdns.devices.listen((device) {
      if (!_controller.isClosed) {
        _controller.add(device);
      }
    });
    try {
      await _mdns.start(snapshot);
    } catch (_) {
      // Bonjour/mDNS can be unavailable on restricted networks; UDP remains.
    }
  }

  Future<void> _acquireNetworkDiscoveryLock() async {
    if (!Platform.isAndroid || _networkDiscoveryLockHeld) return;
    try {
      await _networkChannel.invokeMethod<void>('acquireWifiMulticastLock');
      _networkDiscoveryLockHeld = true;
    } on MissingPluginException {
      // Desktop and older mobile builds do not expose this helper.
    } catch (_) {
      // UDP discovery can still work on some devices without the lock.
    }
  }

  Future<void> _releaseNetworkDiscoveryLock() async {
    if (!Platform.isAndroid || !_networkDiscoveryLockHeld) return;
    try {
      await _networkChannel.invokeMethod<void>('releaseWifiMulticastLock');
    } catch (_) {
      // Nothing useful to do during shutdown.
    } finally {
      _networkDiscoveryLockHeld = false;
    }
  }

  void _handleDatagram(Datagram datagram) {
    try {
      final decoded = jsonDecode(utf8.decode(datagram.data));
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['type'] != 'device_announce') return;
      if (!_isAirLinkDeviceInfo(decoded)) return;
      final announcedDeviceId = decoded['deviceId']?.toString();
      if (announcedDeviceId == _deviceId ||
          announcedDeviceId == _identity?.deviceId) {
        return;
      }

      final name = decoded['deviceName']?.toString().trim();
      final port = decoded['port'];
      if (name == null || name.isEmpty || port is! int) return;

      _controller.add(
        DiscoveredDevice(
          deviceId: announcedDeviceId ?? datagram.address.address,
          deviceName: name,
          deviceType: _parseDeviceType(decoded['deviceType']?.toString()),
          ip: datagram.address.address,
          port: port,
          lastSeen: DateTime.now(),
          identityPublicKey: decoded['identityPublicKey']?.toString(),
          identityFingerprint: decoded['identityFingerprint']?.toString(),
        ),
      );
    } catch (_) {
      // Ignore malformed packets from other apps on the LAN.
    }
  }

  Future<void> _scanSubnet(DiscoverySnapshot snapshot) async {
    final subnetPrefix = _subnetPrefix(snapshot.localIp);
    if (subnetPrefix == null) return;

    final localLastOctet = _lastOctet(snapshot.localIp);
    final addresses = [
      for (var host = 1; host <= 254; host++)
        if (host != localLastOctet) '$subnetPrefix.$host',
    ];

    const batchSize = 32;
    for (var start = 0; start < addresses.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, addresses.length);
      await Future.wait(addresses.sublist(start, end).map(_probeDeviceInfo));
      if (_controller.isClosed) return;
    }
  }

  Future<void> _probeDeviceInfo(String ip) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 350);
    try {
      final request = await client
          .getUrl(Uri.parse('http://$ip:$serverPort/api/device/info'))
          .timeout(const Duration(milliseconds: 500));
      final response = await request.close().timeout(
        const Duration(milliseconds: 700),
      );
      if (response.statusCode != HttpStatus.ok) return;

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(milliseconds: 700));
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return;
      if (!_isAirLinkDeviceInfo(decoded)) return;

      final name = decoded['deviceName']?.toString().trim();
      if (name == null || name.isEmpty) return;

      _controller.add(
        DiscoveredDevice(
          deviceId: decoded['deviceId']?.toString() ?? 'probe-$ip',
          deviceName: name,
          deviceType: _parseDeviceType(decoded['deviceType']?.toString()),
          ip: ip,
          port: serverPort,
          lastSeen: DateTime.now(),
          identityPublicKey: decoded['identityPublicKey']?.toString(),
          identityFingerprint: decoded['identityFingerprint']?.toString(),
        ),
      );
    } on TimeoutException {
      // Most LAN addresses will not host AirLink; keep probing quiet.
    } on SocketException {
      // Device offline or port closed.
    } on FormatException {
      // Another service may be running on the same port.
    } catch (_) {
      // Discovery must stay best-effort.
    } finally {
      client.close(force: true);
    }
  }

  bool _isAirLinkDeviceInfo(Map<String, dynamic> decoded) {
    if (decoded['appId'] == _appId || decoded['service'] == _appId) {
      return true;
    }
    if (decoded['type'] == 'device_announce' &&
        decoded['protocolVersion'] == 1 &&
        decoded['deviceId']?.toString().startsWith('airlink-') == true) {
      return true;
    }
    return decoded['protocolVersion'] == 1 &&
        decoded['deviceId']?.toString().startsWith('airlink-') == true &&
        decoded['identityPublicKey'] != null &&
        decoded['identityFingerprint'] != null;
  }

  Future<DiscoverySnapshot> _buildSnapshot() async {
    final ip = await _localIp();
    final hostname = _deviceNameOverride ?? await _hostName();
    return DiscoverySnapshot(
      localDeviceId: _identity?.deviceId ?? _deviceId,
      localDeviceName: hostname,
      localDeviceType: _localDeviceType(),
      localIp: ip,
      networkLabel: ip == '127.0.0.1' ? '本机预览' : _networkLabel(ip),
      supported: true,
      identityPublicKey: _identity?.publicKeyBase64,
      identityFingerprint: _identity?.fingerprint,
    );
  }

  String? _normalizeDeviceName(String? value) {
    final name = value?.trim();
    if (name == null || name.isEmpty) return null;
    return name;
  }

  Future<String> _hostName() async {
    try {
      final name = Platform.localHostname.trim();
      if (name.isNotEmpty) return name;
    } catch (_) {
      // Fall through to a platform label.
    }
    return switch (Platform.operatingSystem) {
      'android' => 'Android 设备',
      'ios' => 'iPhone',
      'macos' => 'MacBook',
      'windows' => 'Windows 设备',
      'linux' => 'Linux 设备',
      _ => 'AirLink 设备',
    };
  }

  Future<String> _localIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      final candidates = <_NetworkCandidate>[];
      for (final networkInterface in interfaces) {
        for (final address in networkInterface.addresses) {
          final candidate = _NetworkCandidate(
            interfaceName: networkInterface.name,
            address: address.address,
          );
          if (_isUsableLanCandidate(candidate)) {
            candidates.add(candidate);
          }
        }
      }

      if (candidates.isEmpty) return '127.0.0.1';
      candidates.sort((a, b) => _ipScore(b).compareTo(_ipScore(a)));
      return candidates.first.address;
    } catch (_) {
      return '127.0.0.1';
    }
  }

  DiscoveredDeviceType _localDeviceType() {
    return switch (Platform.operatingSystem) {
      'android' => DiscoveredDeviceType.android,
      'ios' => DiscoveredDeviceType.ios,
      'macos' => DiscoveredDeviceType.macos,
      'windows' => DiscoveredDeviceType.windows,
      'linux' => DiscoveredDeviceType.linux,
      _ => DiscoveredDeviceType.unknown,
    };
  }

  bool _isPrivateLanIp(String address) {
    if (address.startsWith('10.')) return true;
    if (address.startsWith('192.168.')) return true;
    final parts = address.split('.');
    if (parts.length != 4) return false;
    final second = int.tryParse(parts[1]);
    return parts.first == '172' &&
        second != null &&
        second >= 16 &&
        second <= 31;
  }

  bool _isUsableLanCandidate(_NetworkCandidate candidate) {
    if (!_isPrivateLanIp(candidate.address)) return false;
    if (candidate.address.startsWith('169.254.')) return false;

    final name = candidate.interfaceName.toLowerCase();
    final blockedTokens = [
      'vmware',
      'virtual',
      'vethernet',
      'hyper-v',
      'docker',
      'wsl',
      'loopback',
      'bluetooth',
      'vpn',
      'tun',
      'tap',
      'utun',
      'clash',
      'tailscale',
      'zerotier',
      'meta',
      'bridge',
      'npcap',
    ];
    return !blockedTokens.any(name.contains);
  }

  int _ipScore(_NetworkCandidate candidate) {
    final name = candidate.interfaceName.toLowerCase();
    var score = 0;

    if (name.contains('wlan') ||
        name.contains('wi-fi') ||
        name.contains('wifi') ||
        name.contains('wireless')) {
      score += 120;
    }
    if (name == 'en0' || name.startsWith('eth') || name.contains('ethernet')) {
      score += 100;
    }
    if (name.startsWith('en')) score += 80;

    if (candidate.address.startsWith('192.168.')) score += 40;
    if (candidate.address.startsWith('172.')) score += 30;
    if (candidate.address.startsWith('10.')) score += 20;

    return score;
  }

  String _networkLabel(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return ip;
    return '${parts[0]}.${parts[1]}.${parts[2]}.0/24';
  }

  String? _subnetBroadcast(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    return '${parts[0]}.${parts[1]}.${parts[2]}.255';
  }

  String? _subnetPrefix(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    return '${parts[0]}.${parts[1]}.${parts[2]}';
  }

  int? _lastOctet(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    return int.tryParse(parts[3]);
  }

  DiscoveredDeviceType _parseDeviceType(String? value) {
    return switch (value) {
      'android' => DiscoveredDeviceType.android,
      'ios' => DiscoveredDeviceType.ios,
      'macos' => DiscoveredDeviceType.macos,
      'windows' => DiscoveredDeviceType.windows,
      'linux' => DiscoveredDeviceType.linux,
      'web' => DiscoveredDeviceType.web,
      _ => DiscoveredDeviceType.unknown,
    };
  }

  String _deviceTypeToWire(DiscoveredDeviceType value) {
    return switch (value) {
      DiscoveredDeviceType.android => 'android',
      DiscoveredDeviceType.ios => 'ios',
      DiscoveredDeviceType.macos => 'macos',
      DiscoveredDeviceType.windows => 'windows',
      DiscoveredDeviceType.linux => 'linux',
      DiscoveredDeviceType.web => 'web',
      DiscoveredDeviceType.unknown => 'unknown',
    };
  }
}
