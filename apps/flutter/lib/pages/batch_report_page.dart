import 'package:flutter/material.dart';

import '../report_store.dart';
import 'report_page.dart';

/// 批量巡课汇总：把本地保存的报告聚合成一页。
class BatchReportPage extends StatefulWidget {
  const BatchReportPage({super.key});

  @override
  State<BatchReportPage> createState() => _BatchReportPageState();
}

class _BatchReportPageState extends State<BatchReportPage> {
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

  Map<String, double> _dimAvg(List<ReportRecord> list) {
    final acc = <String, List<double>>{};
    for (final r in list) {
      for (final d in r.dimensions) {
        final m = (d as Map);
        final name = m['name']?.toString() ?? '';
        final score = (m['score'] as num?)?.toDouble();
        if (name.isEmpty || score == null) continue;
        acc.putIfAbsent(name, () => []).add(score);
      }
    }
    return acc.map((k, v) => MapEntry(k, v.reduce((a, b) => a + b) / v.length));
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    if (list == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    final scored = list.where((r) => r.total != null).toList();
    final avg = scored.isEmpty ? 0.0 : scored.map((r) => r.total!).reduce((a, b) => a + b) / scored.length;
    final dims = _dimAvg(list);

    return Scaffold(
      appBar: AppBar(title: const Text('批量巡课汇总')),
      body: list.isEmpty
          ? const Center(child: Text('还没有报告，先完成一次课堂分析', style: TextStyle(color: Colors.grey)))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Text('${scored.length} 份报告',
                            style: const TextStyle(fontSize: 12, color: Colors.grey)),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(avg.toStringAsFixed(1),
                                style: Theme.of(context)
                                    .textTheme
                                    .displaySmall
                                    ?.copyWith(fontWeight: FontWeight.bold)),
                            const SizedBox(width: 8),
                            const Text('平均总分'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (dims.isNotEmpty) ...[
                  const Text('各维度平均分', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  ...dims.entries.map((e) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            SizedBox(width: 88, child: Text(e.key, style: const TextStyle(fontSize: 13))),
                            Expanded(
                              child: LinearProgressIndicator(
                                value: (e.value / 100).clamp(0.0, 1.0),
                                minHeight: 8,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(e.value.toStringAsFixed(1), style: const TextStyle(fontSize: 12)),
                          ],
                        ),
                      )),
                  const SizedBox(height: 16),
                ],
                const Text('明细', style: TextStyle(fontWeight: FontWeight.w600)),
                ...list.map((r) => ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 16,
                        child: Text(r.total == null ? '—' : r.total!.toStringAsFixed(0),
                            style: const TextStyle(fontSize: 11)),
                      ),
                      title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${r.createdAt.month}/${r.createdAt.day} · 覆盖率 ${r.coverage}% · ${r.level ?? '证据不足'}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => ReportPage(record: r, title: r.title)),
                      ),
                    )),
              ],
            ),
    );
  }
}
