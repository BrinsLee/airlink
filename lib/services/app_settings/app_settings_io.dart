import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

class AppSettings {
  const AppSettings({
    this.deviceName,
    this.saveDirectory,
    this.autoReceive = true,
    this.askBeforeReceive = true,
    this.trustReceive = false,
    this.encrypt = false,
  });

  final String? deviceName;
  final String? saveDirectory;
  final bool autoReceive;
  final bool askBeforeReceive;
  final bool trustReceive;
  final bool encrypt;

  AppSettings copyWith({
    String? deviceName,
    bool clearDeviceName = false,
    String? saveDirectory,
    bool clearSaveDirectory = false,
    bool? autoReceive,
    bool? askBeforeReceive,
    bool? trustReceive,
    bool? encrypt,
  }) {
    return AppSettings(
      deviceName: clearDeviceName ? null : deviceName ?? this.deviceName,
      saveDirectory: clearSaveDirectory
          ? null
          : saveDirectory ?? this.saveDirectory,
      autoReceive: autoReceive ?? this.autoReceive,
      askBeforeReceive: askBeforeReceive ?? this.askBeforeReceive,
      trustReceive: trustReceive ?? this.trustReceive,
      encrypt: encrypt ?? this.encrypt,
    );
  }

  Map<String, Object?> toJson() {
    return {
      if (deviceName != null && deviceName!.trim().isNotEmpty)
        'deviceName': deviceName!.trim(),
      if (saveDirectory != null && saveDirectory!.trim().isNotEmpty)
        'saveDirectory': saveDirectory!.trim(),
      'autoReceive': autoReceive,
      'askBeforeReceive': askBeforeReceive,
      'trustReceive': trustReceive,
      'encrypt': encrypt,
    };
  }

  factory AppSettings.fromJson(Map<String, Object?> json) {
    final rawDeviceName = json['deviceName'] as String?;
    final deviceName = rawDeviceName?.trim();
    final rawSaveDirectory = json['saveDirectory'] as String?;
    final saveDirectory = rawSaveDirectory?.trim();
    return AppSettings(
      deviceName: deviceName == null || deviceName.isEmpty ? null : deviceName,
      saveDirectory: saveDirectory == null || saveDirectory.isEmpty
          ? null
          : saveDirectory,
      autoReceive: _boolValue(json['autoReceive'], fallback: true),
      askBeforeReceive: _boolValue(json['askBeforeReceive'], fallback: true),
      trustReceive: _boolValue(json['trustReceive']),
      encrypt: _boolValue(json['encrypt']),
    );
  }
}

class AppSettingsStore {
  AppSettingsStore() : _fileOverride = null;

  AppSettingsStore.forFile(File file) : _fileOverride = file;

  final File? _fileOverride;

  Future<AppSettings> load() async {
    final file = await _settingsFile();
    if (!await file.exists()) return const AppSettings();

    final content = await file.readAsString();
    if (content.trim().isEmpty) return const AppSettings();

    final decoded = jsonDecode(content);
    if (decoded is! Map) return const AppSettings();
    return AppSettings.fromJson(Map<String, Object?>.from(decoded));
  }

  Future<void> save(AppSettings settings) async {
    final file = await _settingsFile();
    final directory = file.parent;
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }

    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString(encoder.convert(settings.toJson()));
  }

  Future<File> _settingsFile() async {
    final override = _fileOverride;
    if (override != null) return override;

    final base = await getApplicationDocumentsDirectory();
    return File('${base.path}${Platform.pathSeparator}app_settings.json');
  }
}

bool _boolValue(Object? value, {bool fallback = false}) {
  return value is bool ? value : fallback;
}
