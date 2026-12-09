import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../widgets/native_hls_view.dart';
import '../widgets/player_view.dart';
import 'login_page.dart';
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

  static const _labels = {12: '教师画面', 13: '学生区', 20: '电脑画面'};

  String get _equipmentId => (widget.room['id'] ?? '').toString();
  bool get _onLive => widget.room['ifOnLive'] == true;

  @override
  void initState() {
    super.initState();
    _load();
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
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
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
            ? NativeHlsView(key: ValueKey('n_$url'), url: url)
            : PlayerView(
                key: ValueKey('m_$url'),
                url: url,
                fallbackUrl: _flv(s),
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

  Widget _smallTile(int index) {
    return Draggable<int>(
      data: index,
      feedback: Material(
        color: Colors.transparent,
        child: SizedBox(width: 220, height: 124, child: _player(index)),
      ),
      childWhenDragging: Opacity(opacity: 0.3, child: _player(index)),
      child: GestureDetector(
        onTap: () => setState(() => _main = index),
        child: Stack(
          fit: StackFit.expand,
          children: [_player(index), _titleOverlay(index)],
        ),
      ),
    );
  }

  Widget _threeUp() {
    final streams = _streams ?? const [];
    final others = List<int>.generate(streams.length, (i) => i).where((i) => i != _main).toList();

    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: DragTarget<int>(
              onAcceptWithDetails: (d) {
                final idx = d.data;
                if (idx != _main) setState(() => _main = idx);
              },
              builder: (context, candidate, rejected) => Stack(
                fit: StackFit.expand,
                children: [
                  _player(_main, big: true),
                  _titleOverlay(_main),
                  if (candidate.isNotEmpty)
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.greenAccent, width: 3),
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 1,
            child: Column(
              children: [
                for (var i = 0; i < others.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  Expanded(child: _smallTile(others[i])),
                ],
              ],
            ),
          ),
        ],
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
        title: Text(widget.room['name']?.toString() ?? '教室'),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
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
          const SizedBox(height: 8),
          if (!_loading && _onLive == false && streams.isEmpty)
            Text('平台标记：未开播（${{true: '在播', false: '未播'}[_onLive]}）',
                style: const TextStyle(fontSize: 11, color: Colors.grey)),
          _errorView(),
          if (mainUrl != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: mainUrl));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('流地址已复制，可粘到 Safari 验证')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制流地址', style: TextStyle(fontSize: 12)),
              ),
            ),
          if (streams.length >= 2)
            Wrap(
              spacing: 8,
              children: List.generate(streams.length, (i) {
                return ChoiceChip(
                  label: Text(_label(streams[i])),
                  selected: i == _main,
                  onSelected: (_) => setState(() => _main = i),
                );
              }),
            ),
          const SizedBox(height: 12),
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
                  onPressed: mainUrl == null ? null : () => _showRecordSheet(mainUrl),
                  icon: const Icon(Icons.fiber_manual_record),
                  label: const Text('录制'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Card(
            child: ListTile(
              leading: const Icon(Icons.insights_outlined),
              title: const Text('AI 分析报告'),
              subtitle: const Text('转写 → 六维量表评分 → 证据锚点'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ReportPage()),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showRecordSheet(String url) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('录制', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            const Text('服务端录制：复用拉流连接 + ffmpeg -c copy，零转码。'),
            const SizedBox(height: 8),
            SelectableText(url, style: const TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}
