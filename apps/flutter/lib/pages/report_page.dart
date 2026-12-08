import 'package:flutter/material.dart';

import '../app_state.dart';

/// 课堂分析报告页：调用 BFF /analysis/score，渲染六维评分 + 证据锚点。
class ReportPage extends StatefulWidget {
  const ReportPage({super.key, this.transcript});

  /// 为空时使用 BFF 内置样例（演示用）。
  final Map<String, dynamic>? transcript;

  @override
  State<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends State<ReportPage> {
  Map<String, dynamic>? _report;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await api.scoreLesson(widget.transcript);
      if (!mounted) return;
      setState(() {
        _report = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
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
        title: const Text('AI 分析报告'),
        actions: [IconButton(onPressed: _loading ? null : _run, icon: const Icon(Icons.refresh))],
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
        titleRowColor: Colors.transparent,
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
