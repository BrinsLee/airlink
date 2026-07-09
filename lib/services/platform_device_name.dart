import 'dart:io';

import 'package:flutter/services.dart';

const _deviceChannel = MethodChannel('airlink/device');

Future<String> resolvePlatformDeviceName() async {
  if (Platform.isAndroid) {
    final androidName = await _androidDeviceName();
    if (androidName != null) return androidName;
  }

  final hostname = _usableName(Platform.localHostname);
  if (hostname != null) return hostname;

  return switch (Platform.operatingSystem) {
    'android' => 'Android 设备',
    'ios' => 'iPhone',
    'macos' => 'MacBook',
    'windows' => 'Windows 设备',
    'linux' => 'Linux 设备',
    _ => 'AirLink 设备',
  };
}

Future<String?> _androidDeviceName() async {
  try {
    final name = await _deviceChannel.invokeMethod<String>('getDeviceName');
    return _usableName(name);
  } on MissingPluginException {
    return null;
  } catch (_) {
    return null;
  }
}

String? _usableName(String? value) {
  final name = value?.trim();
  if (name == null || name.isEmpty) return null;

  final lower = name.toLowerCase();
  if (lower == 'localhost' || lower == 'localhost.localdomain') return null;
  if (lower == 'android' || lower == 'unknown') return null;

  return name;
}
