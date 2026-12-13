import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../api_client.dart';
import 'login_page.dart';
import 'live_capture_page.dart';
import 'report_page.dart';
import '../updater.dart';
import 'batch_report_page.dart';
import 'live_rooms_page.dart';
import 'today_live_page.dart';
import 'rooms_page.dart';
import 'settings_page.dart';

/// 首页：平台聚合数据 + 快捷入口 + 今日直播。
class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.user});

  final Map<String, dynamic> user;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Map<String, dynamic>? _summary;
  bool _loading = true;
  String? _error;

  String get _name => widget.user['name']?.toString() ?? '老师';

  @override
  void initState() {
    super.initState();
    // 登录后静默检查更新：有新版本会常驻提示条
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Timer(const Duration(seconds: 2), () {
        if (mounted) Updater.check(context);
      });
    });
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = _summary == null;
      _error = null;
    });
    try {
      final s = await api.homeSummary(refresh: refresh);
      if (!mounted) return;
      setState(() {
        _summary = s;
        _loading = false;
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('在线巡课'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: () => _load(refresh: true),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '设置',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SettingsPage()),
            ),
            icon: const Icon(Icons.settings_outlined),
          ),
          IconButton(
            tooltip: '退出登录',
            onPressed: () => Navigator.of(context).pushAndRemoveUntil(
              MaterialPageRoute(builder: (_) => const LoginPage()),
              (r) => false,
            ),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(refresh: true),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('您好，$_name', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              '${AppState.settings.baseUrl}',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            if (_error != null) _errorCard(),
            _stats(),
            const SizedBox(height: 20),
            _quickActions(),
            const SizedBox(height: 20),
            _todayLive(),
            const SizedBox(height: 24),
            Center(
              child: TextButton.icon(
                onPressed: () => Updater.check(context, silent: false),
                icon: const Icon(Icons.system_update_alt, size: 14, color: Colors.grey),
                label: Text('v$kAppVersion',
                    style: const TextStyle(fontSize: 11, color: Colors.grey)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorCard() => Card(
        color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.4),
        child: ListTile(
          leading: const Icon(Icons.error_outline),
          title: Text(_error!, style: const TextStyle(fontSize: 13)),
          trailing: TextButton(onPressed: () => _load(refresh: true), child: const Text('重试')),
        ),
      );

  List<Map<String, dynamic>> get _items {
    final s = _summary ?? const {};
    final today = (s['today'] as Map?)?.cast<String, dynamic>() ?? const {};
    return ((today['items'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }

  List<Map<String, dynamic>> get _liveRooms =>
      (((_summary ?? const {})['liveRoomList'] as List?) ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();

  void _openLive({String title = '今日直播', bool onlyLive = false, List<Map<String, dynamic>>? liveRooms}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TodayLivePage(
          items: _items,
          title: title,
          onlyLive: onlyLive,
          liveRooms: liveRooms ?? const [],
        ),
      ),
    );
  }

  Widget _stats() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final s = _summary ?? const {};
    final today = (s['today'] as Map?)?.cast<String, dynamic>() ?? const {};
    final schools = s['schools'] ?? '-';
    final liveRooms = s['liveRooms'] ?? '-';
    final total = today['total'] ?? 0;
    final live = today['live'] ?? 0;

    return Column(
      children: [
        Row(
          children: [
            _statCard('学校', '$schools', Icons.school_outlined, Colors.blue,
                () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => RoomsPage(user: widget.user)),
                    )),
            const SizedBox(width: 10),
            _statCard('今日场次', '$total', Icons.event_note_outlined, Colors.orange,
                () => _openLive(title: '今日直播', liveRooms: _liveRooms)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            _statCard('进行中', '$live', Icons.sensors, Colors.green,
                () => _openLive(title: '进行中的直播', onlyLive: true)),
            const SizedBox(width: 10),
            _statCard('在播教室', '$liveRooms', Icons.videocam_outlined, Colors.purple,
                () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => LiveRoomsPage(
                          rooms: (((_summary ?? const {})['liveRoomList'] as List?) ?? const [])
                              .map((e) => (e as Map).cast<String, dynamic>())
                              .toList(),
                        ),
                      ),
                    )),
          ],
        ),
      ],
    );
  }

  Widget _statCard(String label, String value, IconData icon, Color color, [VoidCallback? onTap]) {
    return Expanded(
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: 6),
                  Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                ],
              ),
              const SizedBox(height: 6),
              Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Widget _quickActions() => Column(
        children: [
          _actionCard(
            '在线巡课',
            '选学校 → 选教室 → 看画面',
            Icons.meeting_room_outlined,
            () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => RoomsPage(user: widget.user)),
            ),
          ),
          const SizedBox(height: 10),
          _actionCard(
            '现场听课',
            '麦克风录制 → 准实时转写 → 量表分析',
            Icons.mic_none,
            () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const LiveCapturePage()),
            ),
          ),
          const SizedBox(height: 10),
          _actionCard(
            '报告历史',
            '查看已保存的分析报告',
            Icons.history,
            () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ReportHistoryPage()),
            ),
          ),
          const SizedBox(height: 10),
          _actionCard(
            '录制记录',
            '回放、下载、裁剪与 AI 分析',
            Icons.movie_outlined,
            () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const RecordsPage()),
            ),
          ),
          const SizedBox(height: 10),
          _actionCard(
            '批量汇总',
            '多份报告的维度平均分与明细',
            Icons.analytics_outlined,
            () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const BatchReportPage()),
            ),
          ),
        ],
      );

  Widget _actionCard(String title, String subtitle, IconData icon, VoidCallback onTap) => Card(
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(icon, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(subtitle, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      );

  Widget _todayLive() {
    final s = _summary ?? const {};
    final today = (s['today'] as Map?)?.cast<String, dynamic>() ?? const {};
    final items = ((today['items'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('今日直播', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            const SizedBox(width: 8),
            if (items.isNotEmpty)
              Text('共 ${today['total']} 场', style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
        const SizedBox(height: 8),
        if (items.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('今天暂无直播安排', style: TextStyle(color: Colors.grey))),
            ),
          )
        else
          ...items.map((it) {
            final live = it['state'] == 1;
            return Card(
              child: ListTile(
                dense: true,
                leading: Icon(
                  live ? Icons.sensors : Icons.check_circle_outline,
                  color: live ? Colors.green : Colors.grey,
                  size: 20,
                ),
                title: Text(it['room']?.toString() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${it['school'] ?? ''} · ${it['subject'] ?? ''} · '
                  '${(it['start'] ?? '').toString().substring(11)}-${(it['end'] ?? '').toString().substring(11)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
                trailing: Text(
                  it['stateText']?.toString() ?? '',
                  style: TextStyle(fontSize: 11, color: live ? Colors.green : Colors.grey),
                ),
              ),
            );
          }),
      ],
    );
  }
}
