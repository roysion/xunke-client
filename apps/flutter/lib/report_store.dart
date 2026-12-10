import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 分析报告本地留存。
///
/// 之前的问题：报告只在内存里，返回上一页就丢了。
class ReportRecord {
  ReportRecord({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.total,
    required this.coverage,
    required this.level,
    required this.dimensions,
    this.transcript,
    this.sourceRecordId,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final double? total;
  final int coverage;
  final String? level;
  final List<dynamic> dimensions;
  final Map<String, dynamic>? transcript;

  /// 若报告来自某次录制，记录其 id，便于在录制列表里标记"已分析"
  final String? sourceRecordId;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'total': total,
        'coverage': coverage,
        'level': level,
        'dimensions': dimensions,
        'transcript': transcript,
        'sourceRecordId': sourceRecordId,
      };

  static ReportRecord fromJson(Map<String, dynamic> j) => ReportRecord(
        id: j['id'] as String? ?? '',
        title: j['title'] as String? ?? '课堂分析',
        createdAt: DateTime.tryParse(j['createdAt'] as String? ?? '') ?? DateTime.now(),
        total: (j['total'] as num?)?.toDouble(),
        coverage: (j['coverage'] as num?)?.toInt() ?? 0,
        level: j['level'] as String?,
        dimensions: (j['dimensions'] as List?) ?? const [],
        transcript: (j['transcript'] as Map?)?.cast<String, dynamic>(),
        sourceRecordId: j['sourceRecordId'] as String?,
      );
}

class ReportStore {
  static const _k = 'report_history';
  static const _max = 50;

  static Future<List<ReportRecord>> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getStringList(_k) ?? const [];
    final out = <ReportRecord>[];
    for (final s in raw) {
      try {
        out.add(ReportRecord.fromJson(jsonDecode(s) as Map<String, dynamic>));
      } catch (_) {}
    }
    return out;
  }

  static Future<void> save(ReportRecord r) async {
    final list = await load();
    list.removeWhere((x) => x.id == r.id);
    list.insert(0, r);
    final p = await SharedPreferences.getInstance();
    await p.setStringList(
      _k,
      list.take(_max).map((x) => jsonEncode(x.toJson())).toList(),
    );
  }

  static Future<void> remove(String id) async {
    final list = await load()..removeWhere((x) => x.id == id);
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_k, list.map((x) => jsonEncode(x.toJson())).toList());
  }

  static Future<void> clear() async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_k);
  }
}
