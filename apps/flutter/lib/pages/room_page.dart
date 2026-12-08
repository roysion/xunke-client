import 'package:flutter/material.dart';

import '../app_state.dart';
import '../widgets/player_view.dart';
import 'report_page.dart';

/// 教室详情：取流地址 → 播放（占位）→ 录制（占位）→ AI 分析（占位）。
///
/// 播放器与录制将在后续接入 media_kit（libmpv）与 ffmpeg，
/// 当前先把"取流"这条已验证的链路跑通并展示出来。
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
  String? _playingUrl;

  /// 优先 HLS（四端一致、支持 AES-128），其次 FLV。
  String? _bestUrl(Map<String, dynamic> s) {
    final hls = s['hls']?.toString();
    final flv = s['flv']?.toString();
    if (hls != null && hls.isNotEmpty) return hls;
    if (flv != null && flv.isNotEmpty) return flv;
    return null;
  }

  String? get _liveId => widget.room['currentLiveId']?.toString();

  @override
  void initState() {
    super.initState();
    if (_liveId != null) _load();
  }

  Future<void> _load() async {
    final liveId = _liveId;
    if (liveId == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await api.liveStream(liveId, widget.schoolId);
      if (!mounted) return;
      setState(() {
        _streams = s;
        _loading = false;
        // 取到流即自动开播第一路，减少一次点击
        if (s.isNotEmpty) _playingUrl = _bestUrl(s.first);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final liveId = _liveId;
    return Scaffold(
      appBar: AppBar(title: Text(widget.room['name']?.toString() ?? '教室')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                color: Colors.black,
                child: _playingUrl != null
                    ? PlayerView(url: _playingUrl!, key: ValueKey(_playingUrl))
                    : Center(
                        child: _loading
                            ? const CircularProgressIndicator(color: Colors.white)
                            : Text(
                                liveId == null ? '当前无直播（夜间或未开课）' : '点击「取流」加载画面',
                                style: const TextStyle(color: Colors.white70),
                              ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (_error != null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_streams != null && _streams!.isNotEmpty) ...[
            Text('流地址（${_streams!.length} 路）',
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            ..._streams!.map(
              (s) => Card(
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.link),
                  onTap: () {
                    final u = _bestUrl(s);
                    if (u != null) setState(() => _playingUrl = u);
                  },
                  title: Text('${s['name'] ?? s['streamNo'] ?? '流'}'),
                  subtitle: Text(
                    (s['hls'] ?? s['flv'] ?? '').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: liveId == null ? null : _load,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('取流'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: null,
                  icon: const Icon(Icons.fiber_manual_record),
                  label: const Text('录制'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '录制：复用播放连接 + ffmpeg -c copy（已实测 30s→5MB，零转码）',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
          const SizedBox(height: 24),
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
}
