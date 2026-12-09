import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../app_state.dart';
import 'report_page.dart';

/// 现场听课：录音 → 分片转写 → 准实时量表分析 → 结束后全量分析。
///
/// 为什么是"准实时"而不是真实时：云端流式 ASR 需要长连接常驻，
/// 成本与稳定性都差；这里用 60 秒切片 + 每 5 分钟评一次分，
/// 延迟 1–2 分钟，但对课堂督导足够用。
class LiveCapturePage extends StatefulWidget {
  const LiveCapturePage({super.key});

  @override
  State<LiveCapturePage> createState() => _LiveCapturePageState();
}

class _LiveCapturePageState extends State<LiveCapturePage> {
  static const _scoreEveryChunks = 5;
  static const _autoRotateSeconds = 20; // 自动切片，形成近实时字幕

  final _recorder = AudioRecorder();
  final List<Map<String, dynamic>> _segments = [];
  final List<Map<String, dynamic>> _snapshots = [];

  Timer? _timer;
  int _elapsed = 0;
  int _chunkIndex = 0;
  bool _recording = false;
  bool _busy = false;
  String? _error;
  String? _status;

  @override
  void dispose() {
    _timer?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      if (!await _recorder.hasPermission()) {
        throw '未获得麦克风权限，请在系统设置中允许';
      }
      await _startChunk();
      setState(() {
        _recording = true;
        _busy = false;
        _elapsed = 0;
      });
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        setState(() => _elapsed++);
        // 每 20 秒自动切片上送，避免用户手动点"切一段"
        if (_elapsed % _autoRotateSeconds == 0 && !_busy) {
          _rotateChunk();
        }
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  Future<String> _chunkPath() async {
    final dir = await getTemporaryDirectory();
    final ms = DateTime.now().millisecondsSinceEpoch;
    return '${dir.path}/xunke_${_chunkIndex}_$ms.wav';
  }

  Future<void> _startChunk() async {
    final path = await _chunkPath();
    await _recorder.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1), path: path);
  }

  /// 结束当前分片 → 上传转写 → 视情况触发评分。
  Future<void> _rotateChunk() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final path = await _recorder.stop();
      if (path != null) await _processChunk(path);
      _chunkIndex++;
      if (_recording) await _startChunk();
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _processChunk(String path) async {
    final file = File(path);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    if (bytes.length < 2000) return; // 太短，跳过

    setState(() => _status = '转写中…');
    final res = await api.transcribe(bytes, fileName: 'chunk.wav');
    final segs = ((res['segments'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();

    // 分片时间戳要加上本分片在整节课中的偏移
    final offset = _elapsed * 1000 - (bytes.length ~/ 32);
    setState(() {
      for (final s in segs) {
        _segments.add({
          'start_ms': ((s['start_ms'] as num?)?.toInt() ?? 0) + offset,
          'end_ms': ((s['end_ms'] as num?)?.toInt() ?? 0) + offset,
          'text': s['text'],
        });
      }
      _status = '已转写 ${_segments.length} 句';
    });

    if (_segments.isNotEmpty && _segments.length % (_scoreEveryChunks * 3) == 0) {
      await _scoreSnapshot();
    }
  }

  Future<void> _scoreSnapshot() async {
    setState(() => _status = '量表分析中…');
    try {
      final report = await api.scoreLesson({
        'meta': {'durationMs': _elapsed * 1000},
        'segments': _segments,
      });
      if (!mounted) return;
      setState(() {
        _snapshots.add({
          'at': _elapsed,
          'total': report['total'],
          'coverage': report['coverage'],
          'level': (report['level'] as Map?)?['label'],
        });
        _status = '最近一次分析：${report['total'] ?? '证据不足'}';
      });
    } catch (e) {
      setState(() => _status = '分析失败：$e');
    }
  }

  Future<void> _finish() async {
    setState(() {
      _recording = false;
      _busy = true;
      _status = '收尾中…';
    });
    _timer?.cancel();
    try {
      final path = await _recorder.stop();
      if (path != null) await _processChunk(path);
      if (!mounted) return;
      setState(() => _busy = false);
      if (_segments.isEmpty) {
        setState(() => _error = '没有识别到有效语音，请检查麦克风');
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ReportPage(
            title: '现场听课 ${DateTime.now().month}/${DateTime.now().day} '
                '${DateTime.now().hour.toString().padLeft(2, '0')}:${DateTime.now().minute.toString().padLeft(2, '0')}',
            transcript: {
              'meta': {'durationMs': _elapsed * 1000},
              'segments': _segments,
            },
          ),
        ),
      );
    } catch (e) {
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  String get _clock {
    final m = (_elapsed ~/ 60).toString().padLeft(2, '0');
    final s = (_elapsed % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('现场听课')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  Text(_clock,
                      style: const TextStyle(fontSize: 44, fontWeight: FontWeight.bold, fontFeatures: [FontFeature.tabularFigures()])),
                  const SizedBox(height: 4),
                  Text(
                    _recording ? '录音中 · 每 20 秒自动切片转写' : '未开始',
                    style: TextStyle(color: _recording ? Colors.red : Colors.grey, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy ? null : (_recording ? _rotateChunk : _start),
                          icon: Icon(_recording ? Icons.cut : Icons.mic),
                          label: Text(_recording ? '切一段' : '开始听课'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: (!_recording && _segments.isEmpty) || _busy ? null : _finish,
                          icon: const Icon(Icons.stop_circle_outlined),
                          label: const Text('结束并分析'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_status != null) ...[
            const SizedBox(height: 8),
            Text(_status!, style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12)),
          ],
          if (_snapshots.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('过程分析', style: TextStyle(fontWeight: FontWeight.w600)),
            ..._snapshots.reversed.map((s) => ListTile(
                  dense: true,
                  leading: CircleAvatar(
                    radius: 16,
                    child: Text('${s['total'] ?? '—'}', style: const TextStyle(fontSize: 12)),
                  ),
                  title: Text('${(s['at'] as int) ~/ 60} 分钟 · 覆盖率 ${s['coverage']}%'),
                  subtitle: Text(s['level']?.toString() ?? '证据不足'),
                )),
          ],
          const SizedBox(height: 16),
          Text('已转写 ${_segments.length} 句', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          ..._segments.reversed.take(20).map((s) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '[${((s['start_ms'] as num) / 1000).toStringAsFixed(0)}s] ${s['text']}',
                  style: const TextStyle(fontSize: 13),
                ),
              )),
          const SizedBox(height: 24),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                '说明：每 20 秒自动切片转写（近实时字幕），每约 5 分钟做一次量表评分，'
                '结束后用全部转写做完整分析。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
