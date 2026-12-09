import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'login_page.dart';
import '../widgets/player_view.dart';
import 'report_page.dart';

/// 教室详情：按信号切换单路播放（一个解码器，省带宽），录制与 AI 分析入口。
///
/// 取流接口（实测）：`edu-live/protect/recordEquipment/stream`
/// 参数 `recordEquipmentId`（教室 id）+ `schoolId=0`（区域账号）。
class RoomPage extends StatefulWidget {
  const RoomPage({super.key, required this.room, required this.schoolId});

  final Map<String, dynamic> room;
  final String schoolId;

  @override
  State<RoomPage> createState() => _RoomPageState();
}

class RoomOpenException implements Exception {
  RoomOpenException(this.message, {this.needsRelogin = false});
  final String message;
  final bool needsRelogin;
  @override
  String toString() => needsRelogin ? 'RELOGIN:$message' : message;
}

class _RoomPageState extends State<RoomPage> {
  List<Map<String, dynamic>>? _streams;
  bool _loading = false;
  String? _error;
  int _selected = 0;

  /// 信号编号 → 中文名（实测：12 教师/全景，13 学生区，20 电脑画面）
  static const _labels = {12: '教师画面', 13: '学生区', 20: '电脑画面'};

  String get _equipmentId => (widget.room['id'] ?? '').toString();
  bool get _onLive => widget.room['ifOnLive'] == true;

  @override
  void initState() {
    super.initState();
    // 即使标记未开播也尝试取流：平台 ifOnLive 存在滞后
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
          '无法取流（${opened['message'] ?? '未知'}）'
          ' 状态=${opened['status']} 已尝试启动=${opened['started']} '
          '$attempts',
          needsRelogin: opened['relogin'] == true,
        );
      }
      if (!mounted) return;
      setState(() {
        _streams = s;
        _loading = false;
        _selected = 0;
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

  @override
  Widget build(BuildContext context) {
    final streams = _streams ?? const <Map<String, dynamic>>[];
    final current = streams.isNotEmpty && _selected < streams.length ? streams[_selected] : null;
    final url = current == null ? null : _url(current);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.room['name']?.toString() ?? '教室'),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                color: Colors.black,
                child: url != null
                    ? PlayerView(
                        url: url,
                        fallbackUrl: current == null ? null : _flv(current),
                        key: ValueKey(url),
                      )
                    : Center(
                        child: _loading
                            ? const CircularProgressIndicator(color: Colors.white)
                            : Text(
                                _onLive ? '点击刷新加载画面' : '当前未开播',
                                style: const TextStyle(color: Colors.white70),
                              ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          _errorView(),
          if (url != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: url));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('流地址已复制，可粘到 Safari 验证')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制流地址', style: TextStyle(fontSize: 12)),
              ),
            ),
          if (streams.length > 1)
            Wrap(
              spacing: 8,
              children: List.generate(streams.length, (i) {
                final s = streams[i];
                return ChoiceChip(
                  label: Text(_label(s)),
                  selected: i == _selected,
                  onSelected: (_) => setState(() => _selected = i),
                );
              }),
            ),
          const SizedBox(height: 16),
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
                  onPressed: url == null ? null : () => _showRecordSheet(url),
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
            const Text('服务端录制（推荐）：复用拉流连接 + ffmpeg -c copy，零转码。'),
            const SizedBox(height: 8),
            SelectableText(url, style: const TextStyle(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 16),
            const Text('说明：该流地址带 ticket，有效期约 1 小时，需先取流再录制。',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}
