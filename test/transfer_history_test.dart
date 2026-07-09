import 'dart:io';

import 'package:airlink/services/transfer_history/transfer_history_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'transfer history persists, sorts, deduplicates, and clears records',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('airlink_history_');
      final store = TransferHistoryStore.forFile(
        File('${tempDir.path}/history.json'),
      );

      try {
        final older = TransferHistoryRecord(
          id: 'send-1',
          fileName: 'photo.jpg',
          peer: 'Phone',
          direction: TransferHistoryDirection.send,
          status: TransferHistoryStatus.completed,
          transferredBytes: 128,
          totalBytes: 128,
          updatedAt: DateTime(2026, 1, 1, 8),
        );
        final newer = TransferHistoryRecord(
          id: 'receive-1',
          fileName: 'notes.pdf',
          peer: '192.168.1.88',
          direction: TransferHistoryDirection.receive,
          status: TransferHistoryStatus.failed,
          transferredBytes: 64,
          totalBytes: 128,
          updatedAt: DateTime(2026, 1, 1, 9),
          error: 'network lost',
        );

        await store.add(older);
        await store.add(newer);

        var records = await store.load();
        expect(records.map((item) => item.id), ['receive-1', 'send-1']);

        await store.add(
          TransferHistoryRecord(
            id: 'send-1',
            fileName: 'photo.jpg',
            peer: 'Laptop',
            direction: TransferHistoryDirection.send,
            status: TransferHistoryStatus.completed,
            transferredBytes: 128,
            totalBytes: 128,
            updatedAt: DateTime(2026, 1, 1, 10),
          ),
        );

        records = await store.load();
        expect(records, hasLength(2));
        expect(records.first.id, 'send-1');
        expect(records.first.peer, 'Laptop');

        await store.clear();
        expect(await store.load(), isEmpty);
      } finally {
        await tempDir.delete(recursive: true);
      }
    },
  );
}
