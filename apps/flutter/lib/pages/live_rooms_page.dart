import 'package:flutter/material.dart';

import 'package:video_player/video_player.dart';

import '../app_state.dart';
import 'report_page.dart';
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

String _fileNameOf(Map<String, dynamic> r) {
  final id = r['id']?.toString() ?? '';
  final name = r['name']?.toString() ?? '';
  final safe = name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]+'), '_');
  return '${id}_$safe.mp4';
}

class _RecordPlayerPage extends StatefulWidget {
  const _RecordPlayerPage({required this.name, required this.file});

  final String name;
  final String file;

  @override
  State<_RecordPlayerPage> createState() => _RecordPlayerPageState();
}

class _RecordPlayerPageState extends State<_RecordPlayerPage> {
  VideoPlayerController? _c;
  String? _error;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final c = VideoPlayerController.networkUrl(
      api.recordFileUri(widget.file),
      httpHeaders: api.streamHeaders,
    );
    setState(() => _c = c);
    try {
      await c.initialize();
      await c.play();
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    return Scaffold(
      appBar: AppBar(title: Text(widget.name)),
      body: Center(
        child: _error != null
            ? Padding(padding: const EdgeInsets.all(20), child: Text(_error!))
            : c == null || !c.value.isInitialized
                ? const CircularProgressIndicator()
                : AspectRatio(
                    aspectRatio: c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
                    child: VideoPlayer(c),
                  ),
      ),
    );
  }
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
        actions: [
          IconButton(
            tooltip: '立即清理（按保留天数/容量）',
            onPressed: () async {
              try {
                final r = await api.cleanupRecords();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('已清理 ${r['removed']} 个旧文件')),
                );
                _load();
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('清理失败：$e')));
              }
            },
            icon: const Icon(Icons.cleaning_services_outlined),
          ),
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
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
                            '${r['marks'] != null ? ' · 打点 ${r['marks']}' : ''}'
                            '${r['error'] != null ? ' · ${r['error']}' : ''}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: IconButton(
                            tooltip: '用这段录制生成报告',
                            icon: const Icon(Icons.insights_outlined),
                            onPressed: () async {
                              try {
                                final d = await api.recordDetail(r['id']?.toString() ?? '');
                                final segs = ((d['segments'] as List?) ?? const [])
                                    .map((e) => (e as Map).cast<String, dynamic>())
                                    .toList();
                                final marks = ((d['marks'] as List?) ?? const [])
                                    .map((e) => (e as Map).cast<String, dynamic>())
                                    .toList();
                                if (!context.mounted) return;
                                if (segs.isEmpty) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('这段录制还没有转写内容')),
                                  );
                                  return;
                                }
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => ReportPage(
                                      transcript: {
                                        'meta': {'durationMs': 0},
                                        'segments': segs,
                                      },
                                      marks: marks,
                                      title: r['name']?.toString() ?? '课堂分析',
                                    ),
                                  ),
                                );
                              } catch (e) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('$e')),
                                );
                              }
                            },
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => _RecordPlayerPage(
                                name: r['name']?.toString() ?? '',
                                file: _fileNameOf(r),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
    );
  }
}
