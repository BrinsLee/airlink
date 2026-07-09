import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'discovered_device.dart';

const airLinkMdnsServiceName = '_airlink._tcp.local';
const airLinkMdnsPort = 5353;
const _airLinkAppId = 'airlink';

final _mdnsAddress = InternetAddress('224.0.0.251');

class MdnsDiscoveryService {
  final _controller = StreamController<DiscoveredDevice>.broadcast();
  final _states = <String, _MdnsDeviceState>{};
  final _hostAddresses = <String, String>{};

  RawDatagramSocket? _socket;
  Timer? _queryTimer;
  Timer? _announceTimer;
  DiscoverySnapshot? _snapshot;

  Stream<DiscoveredDevice> get devices => _controller.stream;

  Future<void> start(DiscoverySnapshot snapshot) async {
    _snapshot = snapshot;
    await _openSocket();
    await announceNow();
    await queryNow();
    _queryTimer?.cancel();
    _queryTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => queryNow(),
    );
    _announceTimer?.cancel();
    _announceTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => announceNow(),
    );
  }

  void updateSnapshot(DiscoverySnapshot snapshot) {
    _snapshot = snapshot;
  }

  Future<void> announceNow() async {
    final snapshot = _snapshot;
    final socket = _socket;
    if (snapshot == null || socket == null) return;

    final packet = buildAirLinkMdnsResponse(snapshot);
    socket.send(packet, _mdnsAddress, airLinkMdnsPort);
  }

  Future<void> queryNow() async {
    final socket = _socket;
    if (socket == null) return;

    final packet = buildAirLinkMdnsQuery();
    socket.send(packet, _mdnsAddress, airLinkMdnsPort);
  }

  Future<void> dispose() async {
    _queryTimer?.cancel();
    _announceTimer?.cancel();
    _socket?.close();
    await _controller.close();
  }

  Future<void> _openSocket() async {
    if (_socket != null) return;

    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      airLinkMdnsPort,
      reuseAddress: true,
      reusePort: true,
    );
    socket.multicastLoopback = false;
    try {
      socket.joinMulticast(_mdnsAddress);
    } catch (_) {
      // Some platforms join mDNS implicitly or reject duplicate joins.
    }
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final datagram = socket.receive();
      if (datagram == null) return;
      _handleDatagram(datagram);
    });
    _socket = socket;
  }

  void _handleDatagram(Datagram datagram) {
    final snapshot = _snapshot;
    try {
      final packet = _parseMdnsPacket(datagram.data);
      if (packet.questions.any(_isAirLinkPtrQuestion)) {
        unawaited(announceNow());
      }
      _handleRecords(packet.records, datagram.address.address, snapshot);
    } catch (_) {
      // mDNS is best-effort; malformed LAN packets should stay quiet.
    }
  }

  bool _isAirLinkPtrQuestion(_MdnsQuestion question) {
    return question.type == _DnsType.ptr &&
        _normalizeDnsName(question.name) == airLinkMdnsServiceName;
  }

  void _handleRecords(
    List<_MdnsRecord> records,
    String sourceAddress,
    DiscoverySnapshot? snapshot,
  ) {
    final instanceNames = <String>{};

    for (final record in records) {
      final name = _normalizeDnsName(record.name);
      if (record.type == _DnsType.ptr && name == airLinkMdnsServiceName) {
        final instance = _normalizeDnsName(_decodeNameData(record));
        if (instance.isNotEmpty) {
          instanceNames.add(instance);
          _states.putIfAbsent(instance, () => _MdnsDeviceState(instance));
        }
      }
    }

    for (final record in records) {
      final name = _normalizeDnsName(record.name);
      switch (record.type) {
        case _DnsType.srv:
          final srv = _decodeSrvData(record);
          final state = _states.putIfAbsent(name, () => _MdnsDeviceState(name));
          state.port = srv.port;
          state.host = _normalizeDnsName(srv.target);
          instanceNames.add(name);
        case _DnsType.txt:
          final txt = _decodeTxtData(record.data);
          final state = _states.putIfAbsent(name, () => _MdnsDeviceState(name));
          state.txt.addAll(txt);
          instanceNames.add(name);
        case _DnsType.a:
          if (record.data.length == 4) {
            final ip = record.data.join('.');
            _hostAddresses[name] = ip;
            for (final state in _states.values) {
              if (state.host == name) instanceNames.add(state.instance);
            }
          }
        default:
          break;
      }
    }

    for (final instance in instanceNames) {
      _emitIfComplete(instance, sourceAddress, snapshot);
    }
  }

  void _emitIfComplete(
    String instance,
    String sourceAddress,
    DiscoverySnapshot? snapshot,
  ) {
    final state = _states[instance];
    if (state == null) return;

    final txt = state.txt;
    if (!_isAirLinkTxt(txt)) return;

    final deviceId = txt['id'] ?? txt['deviceId'] ?? instance;
    if (deviceId == snapshot?.localDeviceId) return;

    final name = txt['name'] ?? _displayNameFromInstance(instance);
    final ip = state.host == null ? null : _hostAddresses[state.host!];
    final address = ip ?? sourceAddress;
    final port = state.port;
    if (name.trim().isEmpty || port == null || address.isEmpty) return;

    _controller.add(
      DiscoveredDevice(
        deviceId: deviceId,
        deviceName: name,
        deviceType: _parseDeviceType(txt['type']),
        ip: address,
        port: port,
        lastSeen: DateTime.now(),
        identityPublicKey: txt['pub'],
        identityFingerprint: txt['fp'],
      ),
    );
  }
}

Uint8List buildAirLinkMdnsQuery() {
  final builder = _DnsWriter();
  builder.writeUint16(0);
  builder.writeUint16(0);
  builder.writeUint16(1);
  builder.writeUint16(0);
  builder.writeUint16(0);
  builder.writeUint16(0);
  builder.writeName(airLinkMdnsServiceName);
  builder.writeUint16(_DnsType.ptr);
  builder.writeUint16(1);
  return builder.toBytes();
}

Uint8List buildAirLinkMdnsResponse(
  DiscoverySnapshot snapshot, {
  bool includeAppMarker = true,
}) {
  final hostName = _hostNameForSnapshot(snapshot);
  final instanceName = _instanceNameForSnapshot(snapshot);
  final txt = {
    if (includeAppMarker) 'appId': _airLinkAppId,
    if (includeAppMarker) 'service': _airLinkAppId,
    'id': snapshot.localDeviceId,
    'name': snapshot.localDeviceName,
    'type': _deviceTypeToWire(snapshot.localDeviceType),
    if (snapshot.identityPublicKey != null) 'pub': snapshot.identityPublicKey!,
    if (snapshot.identityFingerprint != null)
      'fp': snapshot.identityFingerprint!,
  };

  final records = <_MdnsRecord>[
    _MdnsRecord.ptr(airLinkMdnsServiceName, instanceName),
    _MdnsRecord.srv(instanceName, port: 53318, target: hostName),
    _MdnsRecord.txt(instanceName, txt),
    if (_isIpv4(snapshot.localIp)) _MdnsRecord.a(hostName, snapshot.localIp),
  ];

  final builder = _DnsWriter();
  builder.writeUint16(0);
  builder.writeUint16(0x8400);
  builder.writeUint16(0);
  builder.writeUint16(records.length);
  builder.writeUint16(0);
  builder.writeUint16(0);
  for (final record in records) {
    _writeRecord(builder, record);
  }
  return builder.toBytes();
}

List<DiscoveredDevice> extractAirLinkMdnsDevices(
  List<int> bytes,
  String sourceAddress, {
  String? localDeviceId,
}) {
  final extractor = _MdnsDeviceExtractor(localDeviceId: localDeviceId);
  final packet = _parseMdnsPacket(bytes);
  return extractor.extract(packet.records, sourceAddress);
}

_MdnsPacket _parseMdnsPacket(List<int> bytes) {
  if (bytes.length < 12) throw const FormatException('DNS header too short');
  final reader = _DnsReader(bytes);
  reader.readUint16();
  reader.readUint16();
  final questionCount = reader.readUint16();
  final answerCount = reader.readUint16();
  final authorityCount = reader.readUint16();
  final additionalCount = reader.readUint16();

  final questions = <_MdnsQuestion>[];
  for (var i = 0; i < questionCount; i++) {
    final name = reader.readName();
    final type = reader.readUint16();
    reader.readUint16();
    questions.add(_MdnsQuestion(name, type));
  }

  final records = <_MdnsRecord>[];
  final recordCount = answerCount + authorityCount + additionalCount;
  for (var i = 0; i < recordCount; i++) {
    final name = reader.readName();
    final type = reader.readUint16();
    reader.readUint16();
    reader.readUint32();
    final length = reader.readUint16();
    final dataOffset = reader.offset;
    final data = reader.readBytes(length);
    records.add(
      _MdnsRecord(
        name: name,
        type: type,
        data: data,
        packetData: bytes,
        dataOffset: dataOffset,
      ),
    );
  }
  return _MdnsPacket(questions: questions, records: records);
}

void _writeRecord(_DnsWriter builder, _MdnsRecord record) {
  builder.writeName(record.name);
  builder.writeUint16(record.type);
  builder.writeUint16(1);
  builder.writeUint32(120);
  builder.writeUint16(record.data.length);
  builder.writeBytes(record.data);
}

String _decodeNameData(_MdnsRecord record) {
  final reader = _recordDataReader(record);
  return reader.readName();
}

_SrvData _decodeSrvData(_MdnsRecord record) {
  final reader = _recordDataReader(record);
  reader.readUint16();
  reader.readUint16();
  final port = reader.readUint16();
  final target = reader.readName();
  return _SrvData(port: port, target: target);
}

_DnsReader _recordDataReader(_MdnsRecord record) {
  final packetData = record.packetData;
  final dataOffset = record.dataOffset;
  if (packetData != null && dataOffset != null) {
    return _DnsReader(packetData)..seek(dataOffset);
  }
  return _DnsReader(record.data);
}

Map<String, String> _decodeTxtData(List<int> data) {
  final txt = <String, String>{};
  var offset = 0;
  while (offset < data.length) {
    final length = data[offset];
    offset += 1;
    if (offset + length > data.length) break;
    final value = utf8.decode(data.sublist(offset, offset + length));
    offset += length;
    final separator = value.indexOf('=');
    if (separator <= 0) continue;
    txt[value.substring(0, separator)] = value.substring(separator + 1);
  }
  return txt;
}

String _instanceNameForSnapshot(DiscoverySnapshot snapshot) {
  final suffix = snapshot.localDeviceId
      .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
      .toLowerCase();
  final label = _sanitizeLabel('${snapshot.localDeviceName}-$suffix');
  return '$label.$airLinkMdnsServiceName';
}

String _hostNameForSnapshot(DiscoverySnapshot snapshot) {
  final suffix = snapshot.localDeviceId
      .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
      .toLowerCase();
  return 'airlink-$suffix.local';
}

String _sanitizeLabel(String value) {
  final ascii = value
      .replaceAll(RegExp(r'[^a-zA-Z0-9 -]'), '-')
      .replaceAll(RegExp(r'-+'), '-')
      .trim();
  if (ascii.isEmpty) return 'AirLink';
  return ascii.length <= 48 ? ascii : ascii.substring(0, 48);
}

String _displayNameFromInstance(String instance) {
  final suffix = '.$airLinkMdnsServiceName';
  if (!instance.endsWith(suffix)) return instance;
  return instance.substring(0, instance.length - suffix.length);
}

String _normalizeDnsName(String name) {
  final trimmed = name.trim();
  final withoutDot = trimmed.endsWith('.')
      ? trimmed.substring(0, trimmed.length - 1)
      : trimmed;
  return withoutDot.toLowerCase();
}

bool _isIpv4(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return false;
  return parts.every((part) {
    final value = int.tryParse(part);
    return value != null && value >= 0 && value <= 255;
  });
}

bool _isAirLinkTxt(Map<String, String> txt) {
  return txt['appId'] == _airLinkAppId || txt['service'] == _airLinkAppId;
}

String _deviceTypeToWire(DiscoveredDeviceType type) {
  return switch (type) {
    DiscoveredDeviceType.android => 'android',
    DiscoveredDeviceType.ios => 'ios',
    DiscoveredDeviceType.macos => 'macos',
    DiscoveredDeviceType.windows => 'windows',
    DiscoveredDeviceType.linux => 'linux',
    DiscoveredDeviceType.web => 'web',
    DiscoveredDeviceType.unknown => 'unknown',
  };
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

class _MdnsPacket {
  const _MdnsPacket({required this.questions, required this.records});

  final List<_MdnsQuestion> questions;
  final List<_MdnsRecord> records;
}

class _MdnsQuestion {
  const _MdnsQuestion(this.name, this.type);

  final String name;
  final int type;
}

class _MdnsRecord {
  const _MdnsRecord({
    required this.name,
    required this.type,
    required this.data,
    this.packetData,
    this.dataOffset,
  });

  factory _MdnsRecord.ptr(String name, String target) {
    final writer = _DnsWriter()..writeName(target);
    return _MdnsRecord(name: name, type: _DnsType.ptr, data: writer.toBytes());
  }

  factory _MdnsRecord.srv(
    String name, {
    required int port,
    required String target,
  }) {
    final writer = _DnsWriter()
      ..writeUint16(0)
      ..writeUint16(0)
      ..writeUint16(port)
      ..writeName(target);
    return _MdnsRecord(name: name, type: _DnsType.srv, data: writer.toBytes());
  }

  factory _MdnsRecord.txt(String name, Map<String, String> values) {
    final writer = _DnsWriter();
    for (final entry in values.entries) {
      final bytes = utf8.encode('${entry.key}=${entry.value}');
      final length = bytes.length > 255 ? 255 : bytes.length;
      writer.writeUint8(length);
      writer.writeBytes(bytes.take(length).toList());
    }
    return _MdnsRecord(name: name, type: _DnsType.txt, data: writer.toBytes());
  }

  factory _MdnsRecord.a(String name, String address) {
    return _MdnsRecord(
      name: name,
      type: _DnsType.a,
      data: address.split('.').map(int.parse).toList(),
    );
  }

  final String name;
  final int type;
  final List<int> data;
  final List<int>? packetData;
  final int? dataOffset;
}

class _SrvData {
  const _SrvData({required this.port, required this.target});

  final int port;
  final String target;
}

class _MdnsDeviceExtractor {
  _MdnsDeviceExtractor({this.localDeviceId});

  final String? localDeviceId;
  final _states = <String, _MdnsDeviceState>{};
  final _hostAddresses = <String, String>{};

  List<DiscoveredDevice> extract(
    List<_MdnsRecord> records,
    String sourceAddress,
  ) {
    final instanceNames = <String>{};

    for (final record in records) {
      final name = _normalizeDnsName(record.name);
      if (record.type == _DnsType.ptr && name == airLinkMdnsServiceName) {
        final instance = _normalizeDnsName(_decodeNameData(record));
        if (instance.isNotEmpty) {
          instanceNames.add(instance);
          _states.putIfAbsent(instance, () => _MdnsDeviceState(instance));
        }
      }
    }

    for (final record in records) {
      final name = _normalizeDnsName(record.name);
      switch (record.type) {
        case _DnsType.srv:
          final srv = _decodeSrvData(record);
          final state = _states.putIfAbsent(name, () => _MdnsDeviceState(name));
          state.port = srv.port;
          state.host = _normalizeDnsName(srv.target);
          instanceNames.add(name);
        case _DnsType.txt:
          final txt = _decodeTxtData(record.data);
          final state = _states.putIfAbsent(name, () => _MdnsDeviceState(name));
          state.txt.addAll(txt);
          instanceNames.add(name);
        case _DnsType.a:
          if (record.data.length == 4) {
            final ip = record.data.join('.');
            _hostAddresses[name] = ip;
            for (final state in _states.values) {
              if (state.host == name) instanceNames.add(state.instance);
            }
          }
        default:
          break;
      }
    }

    return [
      for (final instance in instanceNames)
        ?_deviceFromState(instance, sourceAddress),
    ];
  }

  DiscoveredDevice? _deviceFromState(String instance, String sourceAddress) {
    final state = _states[instance];
    if (state == null) return null;

    final txt = state.txt;
    if (!_isAirLinkTxt(txt)) return null;

    final deviceId = txt['id'] ?? txt['deviceId'] ?? instance;
    if (deviceId == localDeviceId) return null;

    final name = txt['name'] ?? _displayNameFromInstance(instance);
    final ip = state.host == null ? null : _hostAddresses[state.host!];
    final address = ip ?? sourceAddress;
    final port = state.port;
    if (name.trim().isEmpty || port == null || address.isEmpty) return null;

    return DiscoveredDevice(
      deviceId: deviceId,
      deviceName: name,
      deviceType: _parseDeviceType(txt['type']),
      ip: address,
      port: port,
      lastSeen: DateTime.now(),
      identityPublicKey: txt['pub'],
      identityFingerprint: txt['fp'],
    );
  }
}

class _MdnsDeviceState {
  _MdnsDeviceState(this.instance);

  final String instance;
  final txt = <String, String>{};
  String? host;
  int? port;
}

class _DnsType {
  static const a = 1;
  static const ptr = 12;
  static const txt = 16;
  static const srv = 33;
}

class _DnsWriter {
  final _bytes = <int>[];

  void writeUint8(int value) {
    _bytes.add(value & 0xff);
  }

  void writeUint16(int value) {
    _bytes
      ..add((value >> 8) & 0xff)
      ..add(value & 0xff);
  }

  void writeUint32(int value) {
    _bytes
      ..add((value >> 24) & 0xff)
      ..add((value >> 16) & 0xff)
      ..add((value >> 8) & 0xff)
      ..add(value & 0xff);
  }

  void writeBytes(List<int> bytes) {
    _bytes.addAll(bytes);
  }

  void writeName(String name) {
    final normalized = name.endsWith('.')
        ? name.substring(0, name.length - 1)
        : name;
    for (final label in normalized.split('.')) {
      final bytes = utf8.encode(label);
      if (bytes.length > 63) {
        throw const FormatException('DNS label too long');
      }
      writeUint8(bytes.length);
      writeBytes(bytes);
    }
    writeUint8(0);
  }

  Uint8List toBytes() => Uint8List.fromList(_bytes);
}

class _DnsReader {
  _DnsReader(List<int> bytes) : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  var _offset = 0;

  int get offset => _offset;

  void seek(int offset) {
    if (offset < 0 || offset > _bytes.length) {
      throw const FormatException('DNS offset out of range');
    }
    _offset = offset;
  }

  int readUint16() {
    _ensure(2);
    final value = (_bytes[_offset] << 8) | _bytes[_offset + 1];
    _offset += 2;
    return value;
  }

  int readUint32() {
    _ensure(4);
    final value =
        (_bytes[_offset] << 24) |
        (_bytes[_offset + 1] << 16) |
        (_bytes[_offset + 2] << 8) |
        _bytes[_offset + 3];
    _offset += 4;
    return value;
  }

  List<int> readBytes(int length) {
    _ensure(length);
    final value = _bytes.sublist(_offset, _offset + length);
    _offset += length;
    return value;
  }

  String readName() {
    final result = _readNameAt(_offset, <int>{});
    _offset = result.nextOffset;
    return result.name;
  }

  _NameResult _readNameAt(int offset, Set<int> visited) {
    final labels = <String>[];
    var cursor = offset;
    var nextOffset = offset;
    var jumped = false;

    while (true) {
      if (cursor >= _bytes.length) {
        throw const FormatException('DNS name out of range');
      }
      final length = _bytes[cursor];
      if (length == 0) {
        cursor += 1;
        if (!jumped) nextOffset = cursor;
        break;
      }
      if ((length & 0xc0) == 0xc0) {
        if (cursor + 1 >= _bytes.length) {
          throw const FormatException('DNS pointer out of range');
        }
        final pointer = ((length & 0x3f) << 8) | _bytes[cursor + 1];
        if (!visited.add(pointer)) {
          throw const FormatException('DNS pointer loop');
        }
        final pointed = _readNameAt(pointer, visited);
        if (pointed.name.isNotEmpty) labels.add(pointed.name);
        cursor += 2;
        if (!jumped) nextOffset = cursor;
        jumped = true;
        break;
      }
      if ((length & 0xc0) != 0) {
        throw const FormatException('Unsupported DNS label');
      }
      cursor += 1;
      if (cursor + length > _bytes.length) {
        throw const FormatException('DNS label out of range');
      }
      labels.add(utf8.decode(_bytes.sublist(cursor, cursor + length)));
      cursor += length;
      if (!jumped) nextOffset = cursor;
    }

    return _NameResult(labels.join('.'), nextOffset);
  }

  void _ensure(int length) {
    if (_offset + length > _bytes.length) {
      throw const FormatException('DNS packet truncated');
    }
  }
}

class _NameResult {
  const _NameResult(this.name, this.nextOffset);

  final String name;
  final int nextOffset;
}
