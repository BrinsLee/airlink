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
}

class AppSettingsStore {
  Future<AppSettings> load() async => const AppSettings();

  Future<void> save(AppSettings settings) async {}
}
