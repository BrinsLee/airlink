import 'dart:io';

import 'package:airlink/services/app_settings/app_settings_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('app settings persist device name and transfer preferences', () async {
    final tempDir = await Directory.systemTemp.createTemp('airlink_settings_');
    final store = AppSettingsStore.forFile(
      File('${tempDir.path}/settings.json'),
    );

    try {
      expect((await store.load()).encrypt, isFalse);

      await store.save(
        const AppSettings(
          deviceName: '客厅 MacBook',
          saveDirectory: '/Users/lipeilin/Downloads/AirLink',
          autoReceive: false,
          askBeforeReceive: false,
          trustReceive: true,
          encrypt: true,
        ),
      );

      final settings = await store.load();
      expect(settings.deviceName, '客厅 MacBook');
      expect(settings.saveDirectory, '/Users/lipeilin/Downloads/AirLink');
      expect(settings.autoReceive, isFalse);
      expect(settings.askBeforeReceive, isFalse);
      expect(settings.trustReceive, isTrue);
      expect(settings.encrypt, isTrue);

      await store.save(settings.copyWith(deviceName: '书房 Windows'));
      expect((await store.load()).deviceName, '书房 Windows');

      await store.save(settings.copyWith(clearSaveDirectory: true));
      expect((await store.load()).saveDirectory, isNull);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
