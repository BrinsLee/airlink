import 'dart:io';

import 'package:airlink/services/device_identity/device_identity_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'device identity persists key, signs messages, and trusts devices',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'airlink_identity_',
      );
      final store = DeviceIdentityStore.forDirectory(tempDir);

      try {
        final first = await store.loadOrCreate();
        final second = await store.loadOrCreate();

        expect(second.deviceId, first.deviceId);
        expect(second.publicKeyBase64, first.publicKeyBase64);
        expect(second.fingerprint, first.fingerprint);
        expect(second.fingerprint.split(' '), hasLength(8));

        final message = 'pair:${first.deviceId}'.codeUnits;
        final signature = await store.sign(message);
        expect(
          await store.verify(
            message: message,
            signatureBase64: signature,
            publicKeyBase64: first.publicKeyBase64,
          ),
          isTrue,
        );
        expect(
          await store.verify(
            message: 'tampered'.codeUnits,
            signatureBase64: signature,
            publicKeyBase64: first.publicKeyBase64,
          ),
          isFalse,
        );

        await store.trustDevice(
          TrustedDeviceIdentity(
            deviceId: 'airlink-peer',
            deviceName: '客厅 Mac',
            publicKeyBase64: first.publicKeyBase64,
            fingerprint: first.fingerprint,
            trustedAt: DateTime(2026, 7, 8),
            lastIp: '192.168.1.12',
          ),
        );
        await store.trustDevice(
          TrustedDeviceIdentity(
            deviceId: 'airlink-peer-renamed',
            deviceName: '客厅 MacBook',
            publicKeyBase64: first.publicKeyBase64,
            fingerprint: first.fingerprint,
            trustedAt: DateTime(2026, 7, 9),
            lastIp: '192.168.1.13',
          ),
        );

        final trusted = await store.loadTrustedDevices();
        expect(trusted, hasLength(1));
        expect(trusted.single.deviceName, '客厅 MacBook');
        expect(trusted.single.lastIp, '192.168.1.13');

        await store.untrustDevice(first.fingerprint);
        expect(await store.loadTrustedDevices(), isEmpty);
      } finally {
        await tempDir.delete(recursive: true);
      }
    },
  );
}
