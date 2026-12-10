import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../app_state.dart';
import '../report_store.dart';
import 'report_chat_page.dart';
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

String fileNameOf(Map<String, dynamic> r) {
  // 多路录制时文件带信号后缀，优先用服务端返回的实际文件名
  final tracks = (r['tracks'] as List?) ?? const [];
  for (final t in tracks) {
    final f = (t as Map)['file'];
    if (f is String && f.isNotEmpty) return f;
  }
  final id = r['id']?.toString() ?? '';
  final name = r['name']?.toString() ?? '';
  final safe = name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]+'), '_');
  return '${id}_$safe.mp4';
}

List<Map<String, dynamic>> trackListOf(Map<String, dynamic> r) =>
    ((r['tracks'] as List?) ?? const []).map((e) => (e as Map).cast<String, dynamic>()).toList();

/// 录制记录：左滑删除、菜单下载/分析、已分析标记。
class RecordsPage extends StatefulWidget {
  const RecordsPage({super.key});

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> {
  List<Map<String, dynamic>>? _items;
  String? _error;
  Set<String> _analyzed = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await api.records();
      final reports = await ReportStore.load();
      if (!mounted) return;
      setState(() {
        _items = items;
        _analyzed = {
          for (final r in reports)
            if (r.sourceRecordId != null) r.sourceRecordId!,
        };
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _delete(Map<String, dynamic> r) async {
    try {
      await api.deleteRecord(r['id']?.toString() ?? '');
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  Future<void> _download(Map<String, dynamic> r) async {
    try {
      final bytes = await api.downloadRecord(fileNameOf(r));
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/${fileNameOf(r)}');
      await file.writeAsBytes(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已保存到：${file.path}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('下载失败：$e')));
    }
  }

  Future<void> _analyze(Map<String, dynamic> r) async {
    try {
      final d = await api.recordDetail(r['id']?.toString() ?? '');
      final segs = ((d['segments'] as List?) ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final marks = ((d['marks'] as List?) ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      if (!mounted) return;
      if (segs.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这段录制还没有转写内容')),
        );
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ReportPage(
            transcript: {
              'meta': {'durationMs': 0},
              'segments': segs,
            },
            marks: marks,
            title: r['name']?.toString() ?? '课堂分析',
            sourceRecordId: r['id']?.toString(),
          ),
        ),
      );
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _chat(Map<String, dynamic> r) async {
    try {
      final d = await api.recordDetail(r['id']?.toString() ?? '');
      final segs = ((d['segments'] as List?) ?? const []);
      if (!mounted) return;
      if (segs.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这段录制还没有转写内容')),
        );
        return;
      }
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ReportChatPage(
            transcript: {
              'meta': {'durationMs': 0},
              'segments': segs,
            },
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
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
                        final id = r['id']?.toString() ?? '';
                        final mb = ((r['bytes'] as num?) ?? 0) / 1048576;
                        final analyzed = _analyzed.contains(id);

                        return Dismissible(
                          key: ValueKey(id),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: Colors.red,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 20),
                            child: const Icon(Icons.delete, color: Colors.white),
                          ),
                          confirmDismiss: (_) async {
                            return await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('删除录制'),
                                    content: Text('确定删除「${r['name']}」？文件与转写都会删除。'),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
                                    ],
                                  ),
                                ) ??
                                false;
                          },
                          onDismissed: (_) => _delete(r),
                          child: ListTile(
                            leading: Icon(
                              r['status'] == 'recording' ? Icons.fiber_manual_record : Icons.movie_outlined,
                              color: r['status'] == 'recording' ? Colors.red : null,
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(r['name']?.toString() ?? '',
                                      maxLines: 1, overflow: TextOverflow.ellipsis),
                                ),
                                if (analyzed)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: Colors.green.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text('已分析',
                                        style: TextStyle(fontSize: 10, color: Colors.green)),
                                  ),
                              ],
                            ),
                            subtitle: Text(
                              '${r['status']} · ${mb.toStringAsFixed(1)}MB'
                              '${r['marks'] != null && r['marks'] != 0 ? ' · 打点 ${r['marks']}' : ''}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: PopupMenuButton<String>(
                              onSelected: (v) {
                                switch (v) {
                                  case 'play':
                                    Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => RecordPlayerPage(
                                          name: r['name']?.toString() ?? '',
                                          file: fileNameOf(r),
                                          tracks: trackListOf(r),
                                          recordId: id,
                                        ),
                                      ),
                                    );
                                  case 'download':
                                    _download(r);
                                  case 'analyze':
                                    _analyze(r);
                                  case 'chat':
                                    _chat(r);
                                  case 'delete':
                                    _delete(r);
                                }
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 'play', child: Text('播放')),
                                PopupMenuItem(value: 'download', child: Text('下载到设备')),
                                PopupMenuItem(value: 'analyze', child: Text('生成分析报告')),
                                PopupMenuItem(value: 'chat', child: Text('和 AI 聊这节课')),
                                PopupMenuItem(value: 'delete', child: Text('删除')),
                              ],
                            ),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => RecordPlayerPage(
                                  name: r['name']?.toString() ?? '',
                                  file: fileNameOf(r),
                                  tracks: trackListOf(r),
                                  recordId: id,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
    );
  }
}

/// 播放录制：先下载到本地再播（服务端是自签证书，AVPlayer 会拒绝直连）。
class RecordPlayerPage extends StatefulWidget {
  const RecordPlayerPage({
    super.key,
    required this.name,
    required this.file,
    this.tracks = const [],
    this.recordId,
  });

  final String name;
  final String file;
  final List<Map<String, dynamic>> tracks;
  final String? recordId;

  @override
  State<RecordPlayerPage> createState() => _RecordPlayerPageState();
}

class _RecordPlayerPageState extends State<RecordPlayerPage> {
  VideoPlayerController? _c;
  String? _error;
  String _stage = '正在下载…';

  @override
  void initState() {
    super.initState();
    _open();
  }

  String _currentFile = '';

  Future<void> _open() async {
    try {
      _currentFile = _currentFile.isEmpty ? widget.file : _currentFile;
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/$_currentFile');
      if (!await f.exists() || await f.length() == 0) {
        final bytes = await api.downloadRecord(_currentFile);
        await f.writeAsBytes(bytes);
      }
      if (!mounted) return;
      setState(() => _stage = '正在加载…');
      await _c?.dispose();
      final c = VideoPlayerController.file(f);
      await c.initialize();
      await c.play();
      if (!mounted) return;
      setState(() => _c = c);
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
      appBar: AppBar(
        title: Text(widget.name),
        actions: [
          IconButton(
            tooltip: '和 AI 聊聊这段录制',
            icon: const Icon(Icons.chat_bubble_outline),
            onPressed: () async {
              final id = widget.recordId;
              if (id == null) return;
              try {
                final d = await api.recordDetail(id);
                final segs = (d['segments'] as List?) ?? const [];
                if (!mounted) return;
                if (segs.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('这段录制还没有转写内容')),
                  );
                  return;
                }
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ReportChatPage(
                      transcript: {
                        'meta': {'durationMs': 0},
                        'segments': segs,
                      },
                    ),
                  ),
                );
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
              }
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (widget.tracks.length > 1)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  for (final t in widget.tracks)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(t['label']?.toString() ?? '信号${t['no']}',
                            style: const TextStyle(fontSize: 12)),
                        selected: _currentFile == t['file'],
                        onSelected: (_) {
                          setState(() {
                            _currentFile = t['file']?.toString() ?? widget.file;
                            _c = null;
                            _error = null;
                            _stage = '正在下载…';
                          });
                          _open();
                        },
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: Center(
        child: _error != null
            ? Padding(padding: const EdgeInsets.all(20), child: Text(_error!))
            : c == null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(_stage, style: const TextStyle(color: Colors.grey)),
                    ],
                  )
                : AspectRatio(
                    aspectRatio: c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
                    child: VideoPlayer(c),
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
