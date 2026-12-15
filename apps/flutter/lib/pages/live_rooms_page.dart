import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../widgets/marquee_text.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../app_state.dart';
import '../local_proxy.dart';
import '../save_image.dart';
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
                        title: MarqueeText(r['room']?.toString() ?? ''),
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
  // 与服务端保持完全一致：非法字符替换为 _，并截断到 40 字符
  final id = r['id']?.toString() ?? '';
  final name = r['name']?.toString() ?? '';
  var safe = name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]+'), '_');
  if (safe.length > 40) safe = safe.substring(0, 40);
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

String _statusText(dynamic s) {
  switch (s?.toString()) {
    case 'recording':
      return '录制中';
    case 'stopping':
      return '正在结束录制';
    case 'done':
      return '已完成';
    case 'failed':
      return '录制失败';
    case 'interrupted':
      return '被中断';
    default:
      return s?.toString() ?? '';
  }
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
      final name = fileNameOf(r);
      final bytes = await api.downloadRecord(name);
      final tmp = await getTemporaryDirectory();
      final file = File('${tmp.path}/$name');
      await file.writeAsBytes(bytes);

      // 移动端存相册，桌面端存文档目录并提示路径
      if (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android) {
        try {
          await Gal.putVideo(file.path, album: '巡课录制');
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已保存到相册「巡课录制」')),
          );
          return;
        } catch (_) {
          // 没授权就退回文档目录
        }
      }
      final dir = await getApplicationDocumentsDirectory();
      final saved = File('${dir.path}/$name');
      await saved.writeAsBytes(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已保存到：${saved.path}')),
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
                              _statusText(r['status']) + ' · ${mb.toStringAsFixed(1)}MB'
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
                            onTap: () {
                              final st = r['status']?.toString();
                              if (st == 'recording' || st == 'stopping') {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('录制还在进行，结束后才能播放')),
                                );
                                return;
                              }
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
                            },
                          ),
                        );
                      },
                    ),
    );
  }
}

/// 录制回放：三路同屏（左大右二），走本地代理边下边播，支持暂停/截图/分段。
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
  final List<VideoPlayerController> _ctrls = [];
  final List<Map<String, dynamic>> _tracks = [];
  final Set<int> _ready = {};
  final Map<int, String> _trackError = {};
  int _main = 0;
  bool _loading = true;
  bool _downloading = false;
  double _dlPercent = 0;
  String? _error;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _open();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && _ctrls.any((c) => c.value.isInitialized)) setState(() {});
    });
  }

  Future<void> _open() async {
    final list = widget.tracks.isNotEmpty
        ? widget.tracks
        : [
            {'no': 0, 'label': '画面', 'file': widget.file},
          ];
    try {
      // 先占位显示界面，再并行初始化各画面
      for (final t in list) {
        _tracks.add({...t, 'file': t['file']?.toString() ?? widget.file});
      }
      if (mounted) setState(() => _loading = false);

      Future<void> initOne(int idx) async {
        final name = _tracks[idx]['file'] as String;
        try {
          // 先下载到本地再播放：网络流式（本地代理/隧道）容易卡顿，
          // 下载完播放本地文件最稳，也能精确 seek。
          final dir = await getTemporaryDirectory();
          final f = File('${dir.path}/$name');
          if (!await f.exists() || await f.length() == 0) {
            final saved = await api.downloadRecording(
              name,
              onProgress: (received, total) {
                if (!mounted) return;
                setState(() {
                  _downloading = true;
                  _dlPercent = total > 0 ? received / total : 0;
                });
              },
            );
            if (saved != f.path && await File(saved).exists()) {
              await File(saved).copy(f.path);
            }
          }
          if (mounted) setState(() => _downloading = false);
          final c = VideoPlayerController.file(f);
          await c.initialize();
        await c.setLooping(false);
        await c.setVolume(idx == 0 ? 1 : 0);
        if (!mounted) return;
        setState(() {
          while (_ctrls.length <= idx) {
            _ctrls.add(c); // 占位，保证顺序
          }
          _ctrls[idx] = c;
          _ready.add(idx);
        });
        if (idx == 0) await c.play();
        } catch (e) {
          if (mounted) setState(() => _trackError[idx] = '该路暂无画面');
          debugPrint('轨道 $name 初始化失败: $e');
        }
      }

      await Future.wait(List.generate(_tracks.length, initOne));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// 切换主画面只改布局，**不动音量**——改音量会触发 iOS 音频会话重建，表现为卡顿。
  void _selectMain(int i) {
    if (i == _main) return;
    setState(() => _main = i);
  }

  bool get _playing =>
      _ready.isNotEmpty && _ctrls[_main].value.isPlaying;

  /// 三路一起播放/暂停，避免"只动主画面"。
  Future<void> _toggle() async {
    final playing = _ctrls[_main].value.isPlaying;
    for (var i = 0; i < _ctrls.length; i++) {
      if (!_ready.contains(i)) continue;
      try {
        if (playing) {
          await _ctrls[i].pause();
        } else {
          await _ctrls[i].play();
        }
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _seek(double s) async {
    final target = Duration(milliseconds: (s * 1000).round());
    for (var i = 0; i < _ctrls.length; i++) {
      if (!_ready.contains(i)) continue;
      try {
        await _ctrls[i].seekTo(target);
      } catch (_) {}
    }
  }

  Future<void> _snapshot() async {
    try {
      // 优先用服务端合成（三画面拼成一张）
      final id = widget.recordId;
      if (id != null) {
        final at = _ready.isEmpty ? 0 : _ctrls[_main].value.position.inSeconds;
        try {
          final bytes = await api.recordSnapshotAt(id, at);
          final msg = await saveImageBytes(Uint8List.fromList(bytes));
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
          return;
        } catch (e) {
          // 合成截图失败（合成录制已含三画面时不必再合成）时退回本地抓帧
          debugPrint('服务端截图失败，改用本地抓帧: $e');
        }
      }
      final c = _ctrls[_main];
      final at = c.value.position.inSeconds;
      final uri = Uri.parse('http://127.0.0.1:${LocalProxy.port}/snap'
          '?name=${Uri.encodeComponent(_tracks[_main]['file'] as String)}&at=$at');
      final client = HttpClient();
      final req = await client.getUrl(uri);
      final res = await req.close();
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      client.close(force: true);
      try {
        if (!await Gal.hasPermission(toAlbum: true)) {
          await Gal.requestPermission(toAlbum: true);
        }
        await Gal.putImageBytes(Uint8List.fromList(bytes),
            name: 'xunke_${DateTime.now().millisecondsSinceEpoch}',
            album: '巡课录制');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已保存到相册')));
      } catch (_) {
        final dir = await getApplicationDocumentsDirectory();
        final f = File('${dir.path}/snap_${DateTime.now().millisecondsSinceEpoch}.jpg');
        await f.writeAsBytes(bytes);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已保存到：${f.path}')));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('截图失败：$e')));
    }
  }

  Future<void> _clip() async {
    final c = _ctrls[_main];
    final pos = c.value.position.inSeconds;
    final start = pos > 30 ? pos - 30 : 0;
    final end = pos + 30;
    try {
      final name = _tracks[_main]['file'] as String;
      final clipName = await api.clipRecord(name, start, end);
      // 裁好之后立刻下载并存入相册/文档目录，否则用户找不到文件
      final bytes = await api.downloadRecord(clipName);
      final tmp = await getTemporaryDirectory();
      final f = File('${tmp.path}/$clipName');
      await f.writeAsBytes(bytes);
      String where;
      try {
        if (!await Gal.hasPermission(toAlbum: true)) {
          await Gal.requestPermission(toAlbum: true);
        }
        await Gal.putVideo(f.path, album: '巡课录制');
        where = '相册「巡课录制」';
      } catch (e) {
        debugPrint('保存到相册失败: $e');
        final dir = await getApplicationDocumentsDirectory();
        final saved = File('${dir.path}/$clipName');
        await saved.writeAsBytes(bytes);
        where = saved.path;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已截取 ${start}s–${end}s 并保存到$where')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('分段失败：$e')));
    }
  }

  /// 单路画面（合成录制）：按视频真实比例铺满屏幕宽度，不留左右空白
  Widget _singlePlayer() {
    final ratio = _ready.isNotEmpty && _ctrls[_main].value.isInitialized
        ? _ctrls[_main].value.aspectRatio
        : 16 / 9;
    return GestureDetector(
      onTap: _toggle,
      child: Container(
        color: Colors.black,
        child: AspectRatio(
          aspectRatio: ratio <= 0 ? 16 / 9 : ratio,
          child: Stack(
            fit: StackFit.expand,
            children: [
              FittedBox(
                fit: BoxFit.contain,
                child: SizedBox(
                  width: _ctrls[_main].value.size.width,
                  height: _ctrls[_main].value.size.height,
                  child: VideoPlayer(_ctrls[_main]),
                ),
              ),
              if (!_playing && !_downloading)
                const Center(
                  child: Icon(Icons.play_circle, color: Colors.white70, size: 48),
                ),
              if (_downloading)
                Center(
                  child: SizedBox(
                    width: 180,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        LinearProgressIndicator(
                          value: _dlPercent <= 0 || _dlPercent >= 1 ? null : _dlPercent,
                          color: Colors.white,
                          backgroundColor: Colors.white24,
                        ),
                        const SizedBox(height: 8),
                        Text('正在下载 ${(_dlPercent * 100).toStringAsFixed(0)}%',
                            style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _video(int i) {
    if (_trackError.containsKey(i)) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: Text(_trackError[i]!,
              style: const TextStyle(color: Colors.white38, fontSize: 11)),
        ),
      );
    }
    if (!_ready.contains(i) || i >= _ctrls.length) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white54),
          ),
        ),
      );
    }
    final c = _ctrls[i];
    return FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: c.value.size.width,
        height: c.value.size.height,
        child: VideoPlayer(c),
      ),
    );
  }

  @override
  void dispose() {
    _tick?.cancel();
    // 彻底释放，防止退出页面后还有声音
    for (final c in _ctrls) {
      c.pause();
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: MarqueeText(widget.name, style: Theme.of(context).textTheme.titleMedium),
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
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(_error!)))
          : _loading
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text('正在连接…', style: TextStyle(color: Colors.grey)),
                    ],
                  ),
                )
              : Column(
                  children: [
                    if (_tracks.length <= 1)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: _singlePlayer(),
                      )
                    else
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: GestureDetector(
                              onTap: _toggle,
                              child: Container(
                                color: Colors.black,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    _video(_main),
                                    Positioned(
                                      left: 6,
                                      top: 6,
                                      child: _tag(_tracks[_main]['label']?.toString() ?? '画面'),
                                    ),
                                    if (!_playing)
                                      const Center(
                                        child: Icon(Icons.play_circle, color: Colors.white70, size: 48),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 1,
                            child: Column(
                              children: [
                                for (var i = 0; i < _tracks.length; i++)
                                  if (i != _main) ...[
                                    if (i > 1) const SizedBox(height: 6),
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: () => _selectMain(i),
                                        child: Container(
                                          color: Colors.black,
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              _video(i),
                                              Positioned(
                                                left: 4,
                                                top: 4,
                                                child: _tag(_tracks[i]['label']?.toString() ?? '画面', small: true),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (_ctrls.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: ValueListenableBuilder<VideoPlayerValue>(
                        valueListenable: _ctrls[_main],
                        builder: (_, v, __) => Column(
                          children: [
                            Slider(
                              value: v.position.inMilliseconds
                                  .clamp(0, v.duration.inMilliseconds)
                                  .toDouble(),
                              max: v.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
                              onChanged: (x) => _seek(x / 1000),
                            ),
                            Row(
                              children: [
                                IconButton.filled(
                                  onPressed: _toggle,
                                  icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
                                ),
                                const Spacer(),
                                Text(
                                  '${_fmt(v.position)} / ${_fmt(v.duration)}',
                                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                                ),
                                const Spacer(),
                                IconButton(
                                  tooltip: '截图（存相册）',
                                  onPressed: _snapshot,
                                  icon: const Icon(Icons.photo_camera_outlined),
                                ),
                                IconButton(
                                  tooltip: '截取前后 30 秒',
                                  onPressed: _clip,
                                  icon: const Icon(Icons.content_cut),
                                ),
                              ],
                            ),
                          ],
                        ),
                        ),
                      ),
                  ],
                ),
    );
  }

  Widget _tag(String text, {bool small = false}) => DecoratedBox(
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(4)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Text(text, style: TextStyle(color: Colors.white, fontSize: small ? 10 : 11)),
        ),
      );

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}
