import 'package:flutter/material.dart';

import '../app_state.dart';
import 'login_page.dart';
import 'room_page.dart';

/// 按"几路画面正常"分组听课：3 / 2 / 1 / 0。
///
/// 数据来自 BFF `/rooms/quality`（服务端逐路探测亮度，带缓存）。
class QualityPage extends StatefulWidget {
  const QualityPage({super.key, required this.schoolId, required this.schoolName});

  final String schoolId;
  final String schoolName;

  @override
  State<QualityPage> createState() => _QualityPageState();
}

class _QualityPageState extends State<QualityPage> {
  List<Map<String, dynamic>>? _rooms;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.roomQuality(widget.schoolId, refresh: refresh);
      if (!mounted) return;
      setState(() {
        _rooms = list;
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

  List<Map<String, dynamic>> _group(int ok) =>
      (_rooms ?? const []).where((r) => (r['okCount'] as num?)?.toInt() == ok).toList();

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text('信号分组 · ${widget.schoolName}')),
        body: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('正在逐路探测画面…（首次约 10–30 秒）'),
            ],
          ),
        ),
      );
    }
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('信号分组')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
                const SizedBox(height: 8),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(onPressed: _load, child: const Text('重试')),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.of(context).pushAndRemoveUntil(
                    MaterialPageRoute(builder: (_) => const LoginPage()),
                    (route) => false,
                  ),
                  child: const Text('重新登录'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text('信号分组 · ${widget.schoolName}'),
          actions: [
            IconButton(
              tooltip: '重新探测',
              onPressed: () => _load(refresh: true),
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: '3路正常 (${_group(3).length})'),
              Tab(text: '2路 (${_group(2).length})'),
              Tab(text: '1路 (${_group(1).length})'),
              Tab(text: '全不正常 (${_group(0).length})'),
            ],
          ),
        ),
        body: TabBarView(
          children: [3, 2, 1, 0].map((ok) => _list(ok)).toList(),
        ),
      ),
    );
  }

  Widget _list(int ok) {
    final rooms = _group(ok);
    if (rooms.isEmpty) {
      return Center(
        child: Text(
          ok == 0 ? '没有全坏画面的教室 🎉' : '暂无 $ok 路正常的教室',
          style: const TextStyle(color: Colors.grey),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: rooms.length,
      itemBuilder: (_, i) {
        final r = rooms[i];
        final signals = ((r['signals'] as List?) ?? const [])
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList();
        return Card(
          child: ListTile(
            leading: _badge(ok),
            title: Text(r['name']?.toString() ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: signals.map((s) {
                  final good = s['ok'] == true;
                  final label = s['label']?.toString() ?? '';
                  final yavg = s['yavg'];
                  return Chip(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    labelStyle: const TextStyle(fontSize: 11),
                    avatar: Icon(
                      good ? Icons.check_circle : Icons.cancel,
                      size: 14,
                      color: good ? Colors.green : Colors.red,
                    ),
                    label: Text(yavg == null ? '$label 无信号' : '$label ${(yavg as num).toInt()}'),
                  );
                }).toList(),
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => RoomPage(
                  room: {'id': r['id'], 'name': r['name'], 'ifOnLive': true},
                  schoolId: widget.schoolId,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _badge(int ok) {
    final color = ok == 3
        ? Colors.green
        : ok == 2
            ? Colors.orange
            : ok == 1
                ? Colors.deepOrange
                : Colors.red;
    return CircleAvatar(
      backgroundColor: color.withValues(alpha: 0.15),
      child: Text('$ok', style: TextStyle(color: color, fontWeight: FontWeight.bold)),
    );
  }
}
