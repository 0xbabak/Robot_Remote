import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../eval/evaluator.dart';
import '../models/task.dart';

/// A finished test. Records are append-only: there is no API to edit one.
///
/// Integrity: `hash` = SHA-256 of the canonical JSON of every other field,
/// which includes `prevHash` (the previous record's hash, forming a chain).
/// Any later change to the verdict, values or record order is detected by
/// [RecordStore.verify].
class TestRecord {
  TestRecord(this.data);
  final Map<String, dynamic> data;

  String get id => data['id'] as String;
  TaskType get task => TaskType.values.byName(data['task'] as String);
  bool get passed => data['verdict'] == 'GECTI';
  DateTime get startedAt => DateTime.fromMillisecondsSinceEpoch(data['startedAtMs'] as int);
  double get durationS => (data['durationS'] as num).toDouble();
  String get endReason => data['endReason'] as String? ?? '';
  String get hash => data['hash'] as String? ?? '';
  String get prevHash => data['prevHash'] as String? ?? '';
  Map<String, dynamic> get params => (data['params'] as Map?)?.cast<String, dynamic>() ?? {};
  ExpectedMove? get expected =>
      params['expected'] != null ? ExpectedMove.values.byName(params['expected'] as String) : null;
  List<Criterion> get criteria =>
      [for (final c in data['criteria'] as List) Criterion.fromJson((c as Map).cast<String, dynamic>())];
  List<MapEntry<String, String>> get metrics => [
        for (final m in data['metrics'] as List) MapEntry((m as List)[0] as String, m[1] as String),
      ];
  List<Map<String, dynamic>> get telemetry =>
      [for (final e in data['telemetry'] as List? ?? []) (e as Map).cast<String, dynamic>()];
  List<Map<String, dynamic>> get events =>
      [for (final e in data['events'] as List? ?? []) (e as Map).cast<String, dynamic>()];
  List<List<num?>> get track => [for (final e in data['track'] as List? ?? []) (e as List).cast<num?>()];
}

enum IntegrityStatus { ok, recordModified, chainBroken }

extension IntegrityText on IntegrityStatus {
  String get label => switch (this) {
        IntegrityStatus.ok => 'Doğrulandı',
        IntegrityStatus.recordModified => 'Kayıt değiştirilmiş!',
        IntegrityStatus.chainBroken => 'Kayıt zinciri bozuk!',
      };
  bool get isOk => this == IntegrityStatus.ok;
}

String canonicalJson(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((e) => e.toString()).toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(canonicalJson).join(',')}]';
  return jsonEncode(v);
}

String computeRecordHash(Map<String, dynamic> data) {
  final copy = Map<String, dynamic>.of(data)..remove('hash');
  return sha256.convert(utf8.encode(canonicalJson(copy))).toString();
}

class RecordStore extends ChangeNotifier {
  late Directory dir;
  final List<TestRecord> _records = [];
  final Map<String, IntegrityStatus> _status = {};

  /// Newest first.
  List<TestRecord> get records => List.unmodifiable(_records.reversed);
  IntegrityStatus statusOf(String id) => _status[id] ?? IntegrityStatus.ok;

  Future<void> init({Directory? baseDir}) async {
    final base = baseDir ?? await getApplicationDocumentsDirectory();
    dir = Directory('${base.path}/records');
    await dir.create(recursive: true);
    await reload();
  }

  Future<void> reload() async {
    _records.clear();
    for (final f in dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
      try {
        _records.add(TestRecord((jsonDecode(await f.readAsString()) as Map).cast<String, dynamic>()));
      } catch (_) {}
    }
    _records.sort((a, b) => (a.data['seq'] as int).compareTo(b.data['seq'] as int));
    await verifyAll();
  }

  /// Seals (hashes) and stores a record.
  Future<TestRecord> append(Map<String, dynamic> body) async {
    final seq = _records.isEmpty ? 1 : (_records.last.data['seq'] as int) + 1;
    final id = 'T${seq.toString().padLeft(4, '0')}_${DateTime.now().millisecondsSinceEpoch}';
    final data = Map<String, dynamic>.of(body);
    data['id'] = id;
    data['seq'] = seq;
    data['prevHash'] = _records.isEmpty ? 'GENESIS' : _records.last.hash;
    data['savedAtMs'] = DateTime.now().millisecondsSinceEpoch;
    data['hash'] = computeRecordHash(data);
    final file = File('${dir.path}/$id.json');
    await file.writeAsString(const JsonEncoder.withIndent(' ').convert(data), flush: true);
    final rec = TestRecord(data);
    _records.add(rec);
    _status[id] = IntegrityStatus.ok;
    notifyListeners();
    return rec;
  }

  Future<IntegrityStatus> verify(TestRecord r, {String? expectedPrev}) async {
    if (computeRecordHash(r.data) != r.hash) return IntegrityStatus.recordModified;
    if (expectedPrev != null && r.prevHash != expectedPrev) return IntegrityStatus.chainBroken;
    return IntegrityStatus.ok;
  }

  Future<void> verifyAll() async {
    _status.clear();
    var prev = 'GENESIS';
    for (final r in _records) {
      _status[r.id] = await verify(r, expectedPrev: prev);
      prev = r.hash;
    }
    notifyListeners();
  }

  File jsonFile(TestRecord r) => File('${dir.path}/${r.id}.json');
}
