import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../widgets/native_hls_view.dart';
import '../widgets/player_view.dart';
import 'login_page.dart';
import 'package:file_picker/file_picker.dart';

import 'dart:typed_data';

import '../audio_focus.dart';
import '../save_image.dart';
import '../widgets/marquee_text.dart';
import 'live_rooms_page.dart';
import 'report_page.dart';

class RoomOpenException implements Exception {
  RoomOpenException(this.message, {this.needsRelogin = false});
  final String message;
  final bool needsRelogin;
  @override
  String toString() => needsRelogin ? 'RELOGIN:$message' : message;
}

/// 教室详情：三路画面同屏（左大右二），可点击/拖动切换主画面。
class RoomPage extends StatefulWidget {
  const RoomPage({super.key, required this.room, required this.schoolId});

  final Map<String, dynamic> room;
  final String schoolId;

  @override
  State<RoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends State<RoomPage> {
  List<Map<String, dynamic>>? _streams;
  bool _loading = false;
  String? _error;
  int _main = 0; // 主画面在 _streams 中的下标
  int? _audioNo; // 当前选用的音频信号号（12/13）
  List<Map<String, dynamic>> _signals = const []; // 各路画面健康
  bool _pcAudio = false; // 电脑画面声音（默认关，开了可能有回声）
  String? _recordId;
  int _recordSec = 0;
  Timer? _recTimer;
  Map<String, dynamic>? _live;
  Timer? _liveTimer;

  static const _labels = {12: '教师画面', 13: '学生区', 20: '电脑画面'};

  String get _equipmentId => (widget.room['id'] ?? '').toString();

  @override
  void initState() {
    super.initState();
    _load();
    _restoreRecording();
    _lifecycle = AppLifecycleListener(onResume: _restoreRecording);
  }

  AppLifecycleListener? _lifecycle;

  /// 录制在服务端进行，切后台/来电都不会中断；
  /// 这里只负责回到前台时把"录制中"的界面状态恢复出来。
  Future<void> _restoreRecording() async {
    final p = await SharedPreferences.getInstance();
    final id = p.getString('active_record_id');
    if (id == null || id.isEmpty) return;
    try {
      final st = await api.recordLive(id);
      if (!mounted) return;
      if (st['status'] == 'recording' || st['status'] == 'stopping') {
        final started = DateTime.fromMillisecondsSinceEpoch(
          (st['startedAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
        );
        setState(() {
          _recordId = id;
          _recordSec = DateTime.now().difference(started).inSeconds;
          _live = st;
        });
        _startRecPolling();
      } else {
        await p.remove('active_record_id');
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _recTimer?.cancel();
    _liveTimer?.cancel();
    super.dispose();
  }

  void _startRecPolling() {
    _recTimer?.cancel();
    _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recordSec++);
    });
    _liveTimer?.cancel();
    _liveTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      final id = _recordId;
      if (id == null) return;
      try {
        final st = await api.recordLive(id);
        if (!mounted) return;
        setState(() => _live = st);
      } catch (_) {}
    });
  }

  Future<void> _stopRecord() async {
    final id = _recordId;
    _recTimer?.cancel();
    _liveTimer?.cancel();
    setState(() => _recordId = null);
    if (id != null) {
      try {
        await api.stopRecord(id);
      } catch (_) {}
      final p = await SharedPreferences.getInstance();
      await p.remove('active_record_id');
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('录制已停止，可在「录制记录」查看'),
        action: SnackBarAction(
          label: '查看',
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const RecordsPage()),
          ),
        ),
      ),
    );
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final opened = await api.openRoom(_equipmentId, schoolId: widget.schoolId);
      final s = ((opened['streams'] as List?) ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      if (s.isEmpty) {
        final attempts = ((opened['attempts'] as List?) ?? const [])
            .map((e) => '${e['step']}:${e['ok'] ? 'ok' : (e['msg'] ?? '')}')
            .join(' | ');
        throw RoomOpenException(
          '无法取流（${opened['message'] ?? '未知'}）状态=${opened['status']} $attempts',
          needsRelogin: opened['relogin'] == true,
        );
      }
      if (!mounted) return;
      setState(() {
        _streams = s;
        _loading = false;
        _main = 0;
      });
      _probeSignals();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 探测各路画面，决定用哪一路的音频。
  /// 规则：学生画面正常用学生音频；否则教师画面正常用教师音频；电脑画面始终出声。
  Future<void> _probeSignals() async {
    try {
      final sig = await api.roomSignals(_equipmentId);
      if (!mounted) return;
      int? audio;
      final sp = sig.where((x) => x['no'] == 13).toList();
      final tp = sig.where((x) => x['no'] == 12).toList();
      if (sp.isNotEmpty && sp.first['ok'] == true) {
        audio = 13;
      } else if (tp.isNotEmpty && tp.first['ok'] == true) {
        audio = 12;
      }
      setState(() {
        _signals = sig;
        _audioNo = audio ?? 13; // 探测不到也用固定默认，避免切画面改音频
      });
    } catch (_) {
      // 探测失败不影响播放，默认用主画面音频
    }
  }

  /// 音频策略（与"哪个画面在左边"完全无关）：
  ///   电脑画面音频始终保留
  ///   人声只留一路：学生画面正常→学生，否则教师画面正常→教师
  ///   探测失败时按"学生优先、教师兜底"的固定规则，避免随主画面漂移
  bool _isMuted(int index) {
    final streams = _streams ?? const [];
    if (index >= streams.length) return true;
    final no = (streams[index]['streamNo'] as num?)?.toInt();
    // 电脑画面音频默认关闭：它和教师麦克风会在同一教室形成回声
    if (no == 20) return !_pcAudio;
    final human = _audioNo ?? 13;
    return no != human;
  }

  String _label(Map<String, dynamic> s) {
    final no = (s['streamNo'] as num?)?.toInt();
    return _labels[no] ?? '信号 ${no ?? '?'}';
  }

  String? _hls(Map<String, dynamic> s) {
    final v = s['hls']?.toString();
    return (v != null && v.isNotEmpty) ? v : null;
  }

  String? _flv(Map<String, dynamic> s) {
    final v = s['flv']?.toString();
    return (v != null && v.isNotEmpty) ? v : null;
  }

  String? _url(Map<String, dynamic> s) => _hls(s) ?? _flv(s);

  Widget _player(int index, {bool big = false}) {
    final s = (_streams ?? const [])[index];
    final url = _url(s);
    if (url == null) {
      return const ColoredBox(color: Colors.black, child: Center(child: Text('无地址', style: TextStyle(color: Colors.white54, fontSize: 11))));
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(big ? 12 : 8),
      child: ColoredBox(
        color: Colors.black,
        child: shouldUseNativePlayer(url)
            ? NativeHlsView(key: ValueKey('n_$url'), url: url, muted: _isMuted(index))
            : PlayerView(
                key: ValueKey('m_$url'),
                url: url,
                fallbackUrl: _flv(s),
                muted: _isMuted(index),
              ),
      ),
    );
  }

  Widget _titleOverlay(int index) => Positioned(
        left: 6,
        top: 6,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              _label((_streams ?? const [])[index]),
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
        ),
      );



  /// 三路同屏：左大右二。所有播放器常驻（只改位置），切换画面不重新拉流。
  Widget _threeUp() {
    final streams = _streams ?? const [];
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: LayoutBuilder(
        builder: (context, c) {
          final gap = 6.0;
          final smallW = (c.maxWidth - gap) / 3;
          final bigW = c.maxWidth - smallW - gap;
          final smallH = (c.maxHeight - gap) / 2;

          final others = List<int>.generate(streams.length, (i) => i)
              .where((i) => i != _main)
              .toList();

          final rects = <int, Rect>{
            _main: Rect.fromLTWH(0, 0, bigW, c.maxHeight),
          };
          for (var k = 0; k < others.length; k++) {
            rects[others[k]] = Rect.fromLTWH(bigW + gap, k * (smallH + gap), smallW, smallH);
          }

          return Stack(
            children: [
              for (var i = 0; i < streams.length; i++)
                AnimatedPositioned(
                  key: ValueKey('pos_$i'),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                  left: rects[i]!.left,
                  top: rects[i]!.top,
                  width: rects[i]!.width,
                  height: rects[i]!.height,
                  child: GestureDetector(
                    onTap: i == _main ? null : () => setState(() => _main = i),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _player(i, big: i == _main),
                        _titleOverlay(i),
                        if (i != _main)
                          const IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.fromBorderSide(
                                  BorderSide(color: Colors.white24, width: 1),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  /// 当前量表的维度概要（每维一行，60 秒在"优点/待改进"间切换）
  List<Map<String, dynamic>> get _dimRows {
    final scores = ((_live?['scores'] as List?) ?? const []);
    if (scores.isEmpty) return const [];
    final last = (scores.last as Map);
    return ((last['dimensions'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }

  bool get _showGood => (_recordSec ~/ 60).isEven;

  Widget _dimSummary() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(_showGood ? '优点' : '待改进',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: _showGood ? Colors.green : Colors.redAccent,
                    )),
                const Spacer(),
                Text(_showGood ? '${60 - _recordSec % 60}s 后切换' : '${60 - _recordSec % 60}s 后切换',
                    style: const TextStyle(fontSize: 10, color: Colors.grey)),
              ],
            ),
            const SizedBox(height: 4),
            ..._dimRows.map((d) {
              final name = d['name']?.toString() ?? '';
              final score = (d['score'] as num?)?.toDouble();
              final ok = score != null && score >= 80;
              final showGoodRow = _showGood == ok;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    SizedBox(
                      width: 64,
                      child: Text(name, style: const TextStyle(fontSize: 12)),
                    ),
                    SizedBox(
                      width: 32,
                      child: Text(score == null ? '—' : score.toStringAsFixed(0),
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                    Expanded(
                      child: Text(
                        showGoodRow
                            ? (ok ? '表现良好，可保持' : '有亮点，但仍可提升')
                            : (ok ? '' : '本段证据偏弱，建议关注'),
                        style: TextStyle(
                          fontSize: 11,
                          color: showGoodRow ? Colors.green : Colors.redAccent,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _recordingBanner() {
    final segs = ((_live?['segments'] as List?) ?? const [])
        .map((e) => (e as Map)['text']?.toString() ?? '')
        .toList();
    final scores = ((_live?['scores'] as List?) ?? const []);
    final last = scores.isNotEmpty ? (scores.last as Map) : null;
    final mm = (_recordSec ~/ 60).toString().padLeft(2, '0');
    final ss = (_recordSec % 60).toString().padLeft(2, '0');

    return Card(
      color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.25),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.fiber_manual_record, color: Colors.red, size: 16),
                const SizedBox(width: 6),
                Text('录制中 $mm:$ss', style: const TextStyle(fontWeight: FontWeight.w600)),
                const Spacer(),
                TextButton.icon(
                  onPressed: _stopRecord,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('停止'),
                ),
              ],
            ),
            Text(
              '已转写 ${(_live?['chunks'] ?? 0)} 段'
              '${last != null ? ' · 最近评分 ${last['total'] ?? '—'}（覆盖率 ${last['coverage']}%）' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            Wrap(
              spacing: 8,
              children: ['提问', '讨论', '演示', '练习']
                  .map((l) => ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(l, style: const TextStyle(fontSize: 11)),
                        onPressed: () async {
                          final id = _recordId;
                          if (id == null) return;
                          try {
                            await api.markRecord(id, l);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('已打点：$l'), duration: const Duration(seconds: 1)),
                            );
                          } catch (_) {}
                        },
                      ))
                  .toList(),
            ),
            if (_dimRows.isNotEmpty) ...[
              const SizedBox(height: 6),
              _dimSummary(),
            ],
            if (segs.isNotEmpty) ...[
              const SizedBox(height: 6),
              const Text('实时字幕', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              SizedBox(
                height: 54,
                child: ListView(
                  children: segs.reversed
                      .take(3)
                      .map((t) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(t, style: const TextStyle(fontSize: 12)),
                          ))
                      .toList(),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _errorView() {
    if (_error == null) return const SizedBox.shrink();
    final needsRelogin = _error!.startsWith('RELOGIN:');
    final text = needsRelogin ? _error!.substring(8) : _error!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12)),
        if (needsRelogin)
          TextButton(
            onPressed: () => Navigator.of(context).pushAndRemoveUntil(
              MaterialPageRoute(builder: (_) => const LoginPage()),
              (r) => false,
            ),
            child: const Text('会话已失效 → 重新登录'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final streams = _streams ?? const <Map<String, dynamic>>[];
    final mainUrl = streams.isEmpty ? null : _url(streams[_main.clamp(0, streams.length - 1)]);

    return Scaffold(
      appBar: AppBar(
        title: MarqueeText(
          widget.room['name']?.toString() ?? '教室',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        actions: [
          IconButton(
            tooltip: '截图（三画面合成）',
            onPressed: _snapping ? null : _snapshot,
            icon: _snapping
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.photo_camera_outlined),
          ),
          IconButton(
            tooltip: '快速切换教室',
            onPressed: _quickSwitch,
            icon: const Icon(Icons.swap_horiz),
          ),
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_loading)
            const AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: Colors.black,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: Colors.white),
                      SizedBox(height: 12),
                      Text('正在启动直播并连接画面…', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    ],
                  ),
                ),
              ),
            )
          else if (streams.length >= 2)
            _threeUp()
          else if (streams.length == 1)
            AspectRatio(aspectRatio: 16 / 9, child: _player(0, big: true))
          else
            const AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: Colors.black,
                child: Center(child: Text('当前未开播', style: TextStyle(color: Colors.white70))),
              ),
            ),
          const SizedBox(height: 6),
          _errorView(),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (var i = 0; i < streams.length; i++)
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(_label(streams[i]), style: const TextStyle(fontSize: 11)),
                        selected: i == _main,
                        onSelected: (_) => setState(() => _main = i),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: _pcAudio ? '关闭电脑声音' : '打开电脑声音',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _pcAudio = !_pcAudio),
                icon: Icon(
                  _pcAudio ? Icons.volume_up : Icons.volume_off,
                  size: 18,
                  color: _pcAudio ? Theme.of(context).colorScheme.primary : Colors.grey,
                ),
              ),
              if (mainUrl != null)
                IconButton(
                  tooltip: '复制流地址',
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: mainUrl));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('流地址已复制'), duration: Duration(seconds: 2)),
                    );
                  },
                  icon: const Icon(Icons.copy, size: 18),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (_recordId != null) _recordingBanner() else
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('取流'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: mainUrl == null ? null : () => _startRecord(mainUrl),
                  icon: const Icon(Icons.fiber_manual_record),
                  label: const Text('录制'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('评价量表', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  const Text(
                    '默认使用内置「六维」品质课堂教学评价量表；也可上传自定义量表后分析。',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickRubricFile,
                          icon: const Icon(Icons.upload_file, size: 18),
                          label: const Text('上传量表'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () {
                            AudioFocus.pauseAll();
                            Navigator.of(context).push(
                              MaterialPageRoute(builder: (_) => const ReportPage()),
                            );
                          },
                          icon: const Icon(Icons.rule, size: 18),
                          label: const Text('内置六维'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(Icons.insights_outlined),
              title: const Text('AI 分析报告'),
              subtitle: const Text('转写 → 量表评分 → 证据锚点'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                AudioFocus.pauseAll();
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ReportPage()),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(Icons.movie_outlined),
              title: const Text('录制记录'),
              subtitle: const Text('查看服务端录制的课堂视频'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                AudioFocus.pauseAll();
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const RecordsPage()),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 选 Excel/JSON 量表文件 → 解析 → 直接分析
  Future<void> _pickRubricFile() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'json'],
      );
      final f = files.isEmpty ? null : files.first;
      if (f == null) return;
      final bytes = await f.readAsBytes();
      Map<String, dynamic>? rubric;
      if (f.name.toLowerCase().endsWith('.json')) {
        rubric = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      } else {
        rubric = await api.parseRubric(bytes);
      }
      if (!mounted) return;
      AudioFocus.pauseAll();
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ReportPage(rubric: rubric, title: '自定义量表 · ${f.name}'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('量表导入失败：$e')));
    }
  }



  bool _snapping = false;

  /// 三画面合成截图（直播与录制中都可用）
  Future<void> _snapshot() async {
    if (_snapping) return;
    setState(() => _snapping = true);
    try {
      final bytes = await api.roomSnapshot(_equipmentId, widget.schoolId);
      final msg = await saveImageBytes(Uint8List.fromList(bytes));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('截图失败：$e')));
    } finally {
      if (mounted) setState(() => _snapping = false);
    }
  }

  /// 快速切换：直接列出**当前学校**的教室，选一个原地替换。
  Future<void> _quickSwitch() async {
    try {
      final rooms = await api.rooms(widget.schoolId);
      if (!mounted) return;
      final health = <String, bool>{};
      // 弹窗先出来，推流状态异步补上
      final room = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        isScrollControlled: true,
        builder: (_) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          maxChildSize: 0.9,
          builder: (context, scroll) {
            api.roomHealth(widget.schoolId).then((h) {
              for (final x in ((h['rooms'] as List?) ?? const [])) {
                health[((x as Map)['id'] ?? '').toString()] = x['streamOk'] == true;
              }
              if (context.mounted) setState(() {});
            }).catchError((_) {});
            return ListView(
              controller: scroll,
              children: [
                ListTile(
                  title: const Text('切换教室', style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${widget.room['schoolName'] ?? ''} · 共 ${rooms.length} 间',
                      style: const TextStyle(fontSize: 12)),
                ),
                if (health.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                const Divider(height: 1),
                ...rooms.map((r) => ListTile(
                      dense: true,
                      leading: Icon(
                        r['ifOnLive'] == true ? Icons.videocam : Icons.videocam_off_outlined,
                        size: 18,
                        color: r['ifOnLive'] == true ? Colors.green : Colors.grey,
                      ),
                      title: Text(r['name']?.toString() ?? '',
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: r['id'] == widget.room['id'] ? FontWeight.w600 : null,
                          )),
                      subtitle: health.isEmpty
                          ? null
                          : Text(
                              health[r['id']?.toString()] == true ? '推流正常' : '无推流',
                              style: TextStyle(
                                fontSize: 11,
                                color: health[r['id']?.toString()] == true
                                    ? Colors.blue
                                    : Colors.grey,
                              ),
                            ),
                      trailing: r['id'] == widget.room['id']
                          ? const Icon(Icons.check, size: 16, color: Colors.green)
                          : null,
                      onTap: () => Navigator.pop(context, r),
                    )),
              ],
            );
          },
        ),
      );
      if (room == null || !mounted) return;
      if (room['id'] == widget.room['id']) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => RoomPage(room: room, schoolId: widget.schoolId),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('切换失败：$e')));
    }
  }

  Future<void> _startRecord(String url) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('开始录制'),
        content: const Text('将在服务端拉流录制（-c copy 零转码），最长 60 分钟。\n录制期间可随时停止。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('开始')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final streams = _streams ?? const [];
      final urls = streams
          .map((x) => {
                'no': (x['streamNo'] as num?)?.toInt() ?? 0,
                'label': _label(x),
                'url': _hls(x) ?? _flv(x) ?? '',
              })
          .where((x) => (x['url'] as String).isNotEmpty)
          .toList();
      final r = await api.startRecord(
        url,
        widget.room['name']?.toString() ?? '课堂录制',
        urls: urls.length > 1 ? urls : null,
      );
      if (!mounted) return;
      final rid = r['id']?.toString();
      setState(() {
        _recordId = rid;
        _recordSec = 0;
        _live = null;
      });
      if (rid != null) {
        final p = await SharedPreferences.getInstance();
        await p.setString('active_record_id', rid);
      }
      _startRecPolling();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('录制失败：$e')));
    }
  }


}
