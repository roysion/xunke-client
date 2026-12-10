import 'package:flutter/material.dart';

import '../app_state.dart';
import 'room_page.dart';

/// 在播教室列表（数据来自首页聚合的扫描明细）。
class LiveRoomsPage extends StatefulWidget {
  const LiveRoomsPage({super.key, required this.rooms});

  final List<Map<String, dynamic>> rooms;

  @override
  State<LiveRoomsPage> createState() => _LiveRoomsPageState();
}

class _LiveRoomsPageState extends State<LiveRoomsPage> {
  String? _school;

  @override
  Widget build(BuildContext context) {
    final schools = <String>{
      for (final r in widget.rooms) (r['school']?.toString() ?? ''),
    }.where((e) => e.isNotEmpty).toList()
      ..sort();
    final rooms = _school == null
        ? widget.rooms
        : widget.rooms.where((r) => r['school']?.toString() == _school).toList();

    return Scaffold(
      appBar: AppBar(title: Text('在播教室（${rooms.length}）')),
      body: Column(
        children: [
          if (schools.length > 1)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                children: [
                  ChoiceChip(
                    label: const Text('全部', style: TextStyle(fontSize: 12)),
                    selected: _school == null,
                    onSelected: (_) => setState(() => _school = null),
                  ),
                  for (final s in schools) ...[
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: Text(s, style: const TextStyle(fontSize: 12)),
                      selected: _school == s,
                      onSelected: (_) => setState(() => _school = s),
                    ),
                  ],
                ],
              ),
            ),
          Expanded(
            child: rooms.isEmpty
                ? const Center(child: Text('当前没有教室在直播', style: TextStyle(color: Colors.grey)))
                : ListView.separated(
              itemCount: rooms.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final r = rooms[i];
                return ListTile(
                  leading: const Icon(Icons.videocam, color: Colors.green),
                  title: Text(r['room']?.toString() ?? ''),
                  subtitle: Text(r['school']?.toString() ?? '', style: const TextStyle(fontSize: 12)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => RoomPage(
                        room: {
                          'id': r['equipmentId'],
                          'name': r['room'],
                          'ifOnLive': true,
                        },
                        schoolId: r['schoolId']?.toString() ?? '0',
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 录制记录列表。
class RecordsPage extends StatefulWidget {
  const RecordsPage({super.key});

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> {
  List<Map<String, dynamic>>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await api.records();
      if (!mounted) return;
      setState(() => _items = items);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('录制记录'),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : _items == null
              ? const Center(child: CircularProgressIndicator())
              : _items!.isEmpty
                  ? const Center(child: Text('还没有录制', style: TextStyle(color: Colors.grey)))
                  : ListView.separated(
                      itemCount: _items!.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final r = _items![i];
                        final mb = ((r['bytes'] as num?) ?? 0) / 1048576;
                        return ListTile(
                          leading: Icon(
                            r['status'] == 'recording' ? Icons.fiber_manual_record : Icons.movie_outlined,
                            color: r['status'] == 'recording' ? Colors.red : null,
                          ),
                          title: Text(r['name']?.toString() ?? ''),
                          subtitle: Text(
                            '${r['status']} · ${mb.toStringAsFixed(1)}MB'
                            '${r['error'] != null ? ' · ${r['error']}' : ''}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        );
                      },
                    ),
    );
  }
}
