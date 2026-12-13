import 'dart:convert';

import 'package:flutter/material.dart';

import '../widgets/marquee_text.dart';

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
  int _probed = 0;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _rooms = null;
      _probed = 0;
      _total = 0;
    });
    try {
      // 1) 先拿教室清单（快），界面立刻可用
      final rooms = await api.rooms(widget.schoolId);
      if (!mounted) return;
      setState(() {
        _rooms = [
          for (final r in rooms)
            {
              'id': r['id'],
              'name': r['name'],
              'okCount': null, // 未探测
              'total': null,
              'phase': 'pending',
            }
        ];
        _total = rooms.length;
        _loading = false;
      });

      // 2) 分批探测（每批 5 间，服务端逐间探测并缓存 30 分钟）
      const batch = 5;
      for (var i = 0; i < rooms.length; i += batch) {
        if (!mounted) return;
        final ids = rooms
            .sublist(i, (i + batch).clamp(0, rooms.length))
            .map((r) => r['id']?.toString() ?? '')
            .where((e) => e.isNotEmpty)
            .toList();
        if (ids.isEmpty) continue;
        try {
          final results = await api.roomQuality(widget.schoolId, ids: ids, refresh: refresh);
          if (!mounted) return;
          setState(() {
            final byId = {for (final r in results) r['id']?.toString() ?? '': r};
            _rooms = (_rooms ?? const []).map((r) {
              final got = byId[r['id']?.toString()];
              return got ?? r;
            }).toList();
            _probed += ids.length;
          });
        } catch (_) {
          if (mounted) setState(() => _probed += ids.length);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 只统计"正在推流、能真正探测画面"的教室
  List<Map<String, dynamic>> _group(int ok) => (_rooms ?? const [])
      .where((r) => r['phase'] == 'live' && (r['okCount'] as num?)?.toInt() == ok)
      .toList();

  /// 未开播 / 离线 / 取不到地址：无法探测画面
  List<Map<String, dynamic>> get _notLive => (_rooms ?? const [])
      .where((r) => r['phase'] == 'idle' || r['phase'] == 'offline' || r['phase'] == 'unknown')
      .toList();

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(
            title: MarqueeText('信号分组 · ${widget.schoolName}',
                style: Theme.of(context).textTheme.titleMedium)),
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
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          title: MarqueeText('信号分组 · ${widget.schoolName}',
              style: Theme.of(context).textTheme.titleMedium),
          actions: [
            IconButton(
              tooltip: '重新探测',
              onPressed: () => _load(refresh: true),
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: '3路正常 (${_group(3).length})'),
              Tab(text: '2路 (${_group(2).length})'),
              Tab(text: '1路 (${_group(1).length})'),
              Tab(text: '全不正常 (${_group(0).length})'),
              Tab(text: '无画面 (${_notLive.length})'),
            ],
          ),
        ),
        body: Column(
          children: [
            if (_probed < _total)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Column(
                  children: [
                    LinearProgressIndicator(
                      value: _total == 0 ? null : _probed / _total,
                      minHeight: 2,
                    ),
                    const SizedBox(height: 4),
                    Text('正在逐间探测信号… $_probed/$_total',
                        style: const TextStyle(fontSize: 11, color: Colors.grey)),
                  ],
                ),
              ),
            Expanded(
              child: TabBarView(
                children: [
                  ...([3, 2, 1, 0].map((ok) => _list(ok))),
                  _listNotLive(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 长按探测：显示平台原始返回，用于定位"网页有流我们没流"
  Future<void> _probe(Map<String, dynamic> room) async {
    final id = room['id']?.toString();
    if (id == null) return;
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('正在诊断…'),
        content: const SizedBox(height: 40, child: Center(child: CircularProgressIndicator())),
      ),
    );
    try {
      final d = await api.probeRoom(id, schoolId: widget.schoolId);
      if (!mounted) return;
      Navigator.of(context).pop();
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(room['name']?.toString() ?? '诊断结果'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: SelectableText(
                const JsonEncoder.withIndent('  ').convert(d),
                style: const TextStyle(fontSize: 10, fontFamily: 'monospace'),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('诊断失败：$e')));
    }
  }

  Widget _listNotLive() {
    final rooms = _notLive;
    if (rooms.isEmpty) {
      return const Center(child: Text('没有未开播的教室', style: TextStyle(color: Colors.grey)));
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      itemCount: rooms.length,
      itemBuilder: (_, i) {
        final r = rooms[i];
        final phase = r['phase']?.toString();
        final (icon, text) = switch (phase) {
          'offline' => (Icons.power_off, '设备离线，无法探测画面'),
          'unknown' => (Icons.warning_amber_outlined, '设备显示已开播，但取不到流地址（可重试）'),
          _ => (Icons.pause_circle_outline, '已尝试启动直播，仍未取到画面'),
        };
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: ListTile(
            dense: true,
            visualDensity: const VisualDensity(vertical: -4, horizontal: -2),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
            minVerticalPadding: 2,
            leading: Icon(icon, size: 16,
                color: phase == 'unknown' ? Colors.orange : Colors.grey),
            title: Text(r['name']?.toString() ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13)),
            subtitle: Text(text, style: const TextStyle(fontSize: 11)),
            onLongPress: () => _probe(r),
          ),
        );
      },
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
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      itemCount: rooms.length,
      itemBuilder: (_, i) {
        final r = rooms[i];
        final signals = ((r['signals'] as List?) ?? const [])
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList();
        // 紧凑两行：第一行教室名，第二行三路信号状态；不用 Card 减少留白
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: ListTile(
            dense: true,
            visualDensity: const VisualDensity(vertical: -4, horizontal: -2),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
            minVerticalPadding: 2,
            leading: _badge(ok),
            title: Text(
              r['name']?.toString() ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Wrap(
                spacing: 10,
                runSpacing: 2,
                children: signals.map((s) {
                  final good = s['ok'] == true;
                  final label = s['label']?.toString() ?? '';
                  final yavg = s['yavg'];
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        good ? Icons.check_circle : Icons.cancel,
                        size: 12,
                        color: good ? Colors.green : Colors.red,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        yavg == null ? '$label 无信号' : '$label ${(yavg as num).toInt()}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ],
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
