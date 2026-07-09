import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

enum TransferHistoryDirection { send, receive }

enum TransferHistoryStatus { completed, failed }

class TransferHistoryRecord {
  const TransferHistoryRecord({
    required this.id,
    required this.fileName,
    required this.peer,
    required this.direction,
    required this.status,
    required this.transferredBytes,
    required this.totalBytes,
    required this.updatedAt,
    this.error,
  });

  final String id;
  final String fileName;
  final String peer;
  final TransferHistoryDirection direction;
  final TransferHistoryStatus status;
  final int transferredBytes;
  final int totalBytes;
  final DateTime updatedAt;
  final String? error;

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'fileName': fileName,
      'peer': peer,
      'direction': direction.name,
      'status': status.name,
      'transferredBytes': transferredBytes,
      'totalBytes': totalBytes,
      'updatedAt': updatedAt.toIso8601String(),
      if (error != null && error!.isNotEmpty) 'error': error,
    };
  }

  factory TransferHistoryRecord.fromJson(Map<String, Object?> json) {
    return TransferHistoryRecord(
      id: _stringValue(json['id'], fallback: _newHistoryId()),
      fileName: _stringValue(json['fileName'], fallback: '未知文件'),
      peer: _stringValue(json['peer'], fallback: '局域网设备'),
      direction: _enumValue(
        TransferHistoryDirection.values,
        json['direction'],
        fallback: TransferHistoryDirection.send,
      ),
      status: _enumValue(
        TransferHistoryStatus.values,
        json['status'],
        fallback: TransferHistoryStatus.completed,
      ),
      transferredBytes: _intValue(json['transferredBytes']),
      totalBytes: _intValue(json['totalBytes']),
      updatedAt:
          DateTime.tryParse(_stringValue(json['updatedAt'])) ?? DateTime.now(),
      error: json['error'] as String?,
    );
  }
}

class TransferHistoryStore {
  TransferHistoryStore() : _fileOverride = null;

  TransferHistoryStore.forFile(File file) : _fileOverride = file;

  final File? _fileOverride;

  Future<List<TransferHistoryRecord>> load() async {
    final file = await _historyFile();
    if (!await file.exists()) return const [];

    final content = await file.readAsString();
    if (content.trim().isEmpty) return const [];

    final decoded = jsonDecode(content);
    if (decoded is! List) return const [];

    final records = <TransferHistoryRecord>[];
    for (final item in decoded) {
      if (item is Map) {
        records.add(
          TransferHistoryRecord.fromJson(Map<String, Object?>.from(item)),
        );
      }
    }
    records.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return records;
  }

  Future<void> add(TransferHistoryRecord record) async {
    final records = await load();
    final withoutDuplicate = records.where((item) => item.id != record.id);
    await save([record, ...withoutDuplicate]);
  }

  Future<void> save(List<TransferHistoryRecord> records) async {
    final file = await _historyFile();
    final directory = file.parent;
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }

    final sorted = [...records]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final encoded = const JsonEncoder.withIndent(
      '  ',
    ).convert(sorted.map((item) => item.toJson()).toList());
    await file.writeAsString(encoded);
  }

  Future<void> clear() => save(const []);

  Future<File> _historyFile() async {
    final override = _fileOverride;
    if (override != null) return override;

    final base = await getApplicationDocumentsDirectory();
    return File('${base.path}${Platform.pathSeparator}transfer_history.json');
  }
}

String _newHistoryId() => 'history-${DateTime.now().microsecondsSinceEpoch}';

String _stringValue(Object? value, {String fallback = ''}) {
  final string = value as String?;
  if (string == null || string.isEmpty) return fallback;
  return string;
}

int _intValue(Object? value) {
  return switch (value) {
    final int number => number,
    final num number => number.toInt(),
    final String string => int.tryParse(string) ?? 0,
    _ => 0,
  };
}

T _enumValue<T extends Enum>(
  List<T> values,
  Object? value, {
  required T fallback,
}) {
  final name = value as String?;
  if (name == null) return fallback;
  return values.firstWhere((item) => item.name == name, orElse: () => fallback);
}
