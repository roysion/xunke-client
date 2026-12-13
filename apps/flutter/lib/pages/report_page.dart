import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../widgets/marquee_text.dart';

import '../app_state.dart';
import '../report_store.dart';
import 'report_chat_page.dart';

/// 课堂分析报告页。
///
/// 两种进入方式：
///   1) 传入 transcript → 现算；
///   2) 传入已保存的 record → 直接展示（不重算、不联网）。
///
/// 计算成功后立即写入本地历史，避免"返回就丢"。
class ReportPage extends StatefulWidget {
  const ReportPage({
    super.key,
    this.transcript,
    this.title = '课堂分析',
    this.record,
    this.rubric,
    this.marks = const [],
    this.sourceRecordId,
  });

  final Map<String, dynamic>? transcript;
  final String title;
  final ReportRecord? record;

  /// 自定义量表（null = 服务端内置六维）
  final Map<String, dynamic>? rubric;

  /// 课堂事件打点（{at: 秒, label: 名称}）
  final List<Map<String, dynamic>> marks;

  /// 来自哪次录制（用于录制列表标记"已分析"）
  final String? sourceRecordId;

  @override
  State<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends State<ReportPage> {
  Map<String, dynamic>? _report;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.record != null) {
      _report = {
        'total': widget.record!.total,
        'coverage': widget.record!.coverage,
        'level': {'label': widget.record!.level},
        'dimensions': widget.record!.dimensions,
        'meta': const {},
      };
    } else {
      _run();
    }
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await api.scoreLesson(widget.transcript, rubric: widget.rubric);
      if (!mounted) return;
      setState(() {
        _report = r;
        _loading = false;
      });
      await _persist(r);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _persist(Map<String, dynamic> r) async {
    try {
      final now = DateTime.now();
      await ReportStore.save(ReportRecord(
        id: now.microsecondsSinceEpoch.toString(),
        title: widget.title,
        createdAt: now,
        total: (r['total'] as num?)?.toDouble(),
        coverage: (r['coverage'] as num?)?.toInt() ?? 0,
        level: (r['level'] as Map?)?['label']?.toString(),
        dimensions: (r['dimensions'] as List?) ?? const [],
        transcript: widget.transcript,
        sourceRecordId: widget.sourceRecordId,
      ));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已保存到报告历史'), duration: Duration(seconds: 2)),
        );
      }
    } catch (_) {
      // 保存失败不影响查看
    }
  }

  static String _ts(int ms) {
    final s = ms ~/ 1000;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.record == null ? 'AI 分析报告' : '历史报告'),
        actions: [
          if (widget.record == null)
            IconButton(onPressed: _loading ? null : _run, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('正在分析课堂…（逐维度评分，约 30–60 秒）'),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _run, child: const Text('重试')),
            ],
          ),
        ),
      );
    }

    final r = _report!;
    final total = (r['total'] as num?)?.toDouble();
    final level = (r['level'] as Map?)?['label']?.toString();
    final coverage = r['coverage'];
    final dims = (r['dimensions'] as List?) ?? const [];
    final meta = (r['meta'] as Map?) ?? const {};

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      total == null ? '—' : total.toStringAsFixed(1),
                      style: Theme.of(context).textTheme.displayMedium?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 8),
                    Text(level ?? '证据不足', style: Theme.of(context).textTheme.titleMedium),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '证据覆盖率 $coverage%'
                  '${(meta['elapsedMs'] != null) ? ' · ${(meta['elapsedMs'] as num) ~/ 1000}s' : ''}'
                  '${(meta['tokens'] != null) ? ' · ${meta['tokens']} tokens' : ''}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (widget.transcript != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.chat_bubble_outline),
              title: const Text('和 AI 聊聊这节课'),
              subtitle: const Text('基于本次课堂转写提问，回答会引用时间戳'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => ReportChatPage(transcript: widget.transcript!),
                ),
              ),
            ),
          ),
        if (widget.marks.isNotEmpty) ...[
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('课堂事件时间轴', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  ...widget.marks.map((m) {
                    final at = (m['at'] as num?)?.toInt() ?? 0;
                    final mm = (at ~/ 60).toString().padLeft(2, '0');
                    final ss = (at % 60).toString().padLeft(2, '0');
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          const Icon(Icons.circle, size: 6, color: Colors.green),
                          const SizedBox(width: 8),
                          Text('$mm:$ss', style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])),
                          const SizedBox(width: 10),
                          Text(m['label']?.toString() ?? '', style: const TextStyle(fontSize: 13)),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        ],
        if (widget.transcript != null) const SizedBox(height: 8),
        ...dims.map((d) => _dimensionCard(context, (d as Map).cast<String, dynamic>())),
      ],
    );
  }

  Widget _dimensionCard(BuildContext context, Map<String, dynamic> d) {
    final score = (d['score'] as num?)?.toDouble();
    final evidence = (d['evidence'] as List?) ?? const [];
    final suggestions = (d['suggestions'] as List?) ?? const [];
    final hit = d['hitRate'];

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        leading: CircleAvatar(
          radius: 20,
          child: Text(score == null ? '—' : score.toStringAsFixed(0), style: const TextStyle(fontSize: 14)),
        ),
        title: Text(d['name']?.toString() ?? ''),
        subtitle: Text(
          '权重 ${d['weight']}% · 置信度 ${((d['confidence'] as num?) ?? 0).toStringAsFixed(2)}'
          '${hit != null ? ' · 证据命中 $hit%' : ''}',
          style: const TextStyle(fontSize: 12),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if ((d['rationale'] as String?)?.isNotEmpty ?? false) ...[
            const Text('评分依据', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(d['rationale'] as String),
            const SizedBox(height: 12),
          ],
          if (evidence.isNotEmpty) ...[
            const Text('证据锚点', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            ...evidence.take(5).map((e) {
              final m = (e as Map).cast<String, dynamic>();
              return InkWell(
                onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('跳转到 ${_ts((m['startMs'] as num?)?.toInt() ?? 0)}（播放器接入后生效）')),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_ts((m['startMs'] as num?)?.toInt() ?? 0),
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.primary)),
                      const SizedBox(width: 8),
                      Expanded(child: Text('“${m['quote']}”', style: const TextStyle(fontSize: 13))),
                    ],
                  ),
                ),
              );
            }),
            const SizedBox(height: 12),
          ],
          if (suggestions.isNotEmpty) ...[
            const Text('改进建议', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            ...suggestions.map((s) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('· $s', style: const TextStyle(fontSize: 13)),
                )),
          ],
        ],
      ),
    );
  }
}

/// 报告历史列表。
class ReportHistoryPage extends StatefulWidget {
  const ReportHistoryPage({super.key});

  @override
  State<ReportHistoryPage> createState() => _ReportHistoryPageState();
}

class _ReportHistoryPageState extends State<ReportHistoryPage> {
  List<ReportRecord>? _list;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = await ReportStore.load();
    if (!mounted) return;
    setState(() => _list = l);
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return Scaffold(
      appBar: AppBar(
        title: const Text('报告历史'),
        actions: [
          if (list != null && list.isNotEmpty)
            IconButton(
              tooltip: '清空',
              onPressed: () async {
                await ReportStore.clear();
                _load();
              },
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
              ? const Center(child: Text('还没有保存的报告', style: TextStyle(color: Colors.grey)))
              : ListView.separated(
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final r = list[i];
                    return ListTile(
                      leading: CircleAvatar(
                        radius: 20,
                        child: Text(r.total == null ? '—' : r.total!.toStringAsFixed(0),
                            style: const TextStyle(fontSize: 13)),
                      ),
                      title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${r.createdAt.month}/${r.createdAt.day} '
                        '${r.createdAt.hour.toString().padLeft(2, '0')}:${r.createdAt.minute.toString().padLeft(2, '0')}'
                        ' · 覆盖率 ${r.coverage}% · ${r.level ?? '证据不足'}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => ReportPage(record: r, title: r.title)),
                      ),
                    );
                  },
                ),
    );
  }
}
