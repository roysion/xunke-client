import 'package:flutter/material.dart';

import '../api_client.dart';
import '../app_state.dart';
import 'login_page.dart';
import 'quality_page.dart';
import 'room_page.dart';

/// 教室列表。
///
/// 区域账号（schoolId=0）必须先选学校——实测 `recordEquipment/page?schoolId=0` 返回空数组。
class RoomsPage extends StatefulWidget {
  const RoomsPage({super.key, required this.user});

  final Map<String, dynamic> user;

  @override
  State<RoomsPage> createState() => _RoomsPageState();
}

class _RoomsPageState extends State<RoomsPage> {
  late List<Map<String, dynamic>> _relations;
  Map<String, dynamic>? _current; // 已选学校
  List<Map<String, dynamic>>? _schools; // 学校列表（null = 不在选校态）
  List<Map<String, dynamic>>? _rooms;
  bool _loading = false;
  String? _error;
  bool _region = false; // 区域级账号，需要选校
  bool _onlyLive = false;
  bool _onlyStreaming = false;
  Map<String, bool> _health = const {}; // equipmentId -> streamOk
  String? _authError;
  bool _healthLoading = false;

  @override
  void initState() {
    super.initState();
    _relations = ((widget.user['relations'] as List?) ?? [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    final first = _relations.isNotEmpty ? _relations.first : null;
    final sid = first?['schoolId']?.toString() ?? '0';
    _region = sid == '0';
    if (_region) {
      _loadSchools();
    } else {
      _current = first;
      _load();
    }
  }

  Future<void> _loadSchools() async {
    setState(() {
      _loading = true;
      _error = null;
      _schools = null;
    });
    try {
      final list = await api.schools();
      if (!mounted) return;
      setState(() {
        _schools = list;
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

  Future<void> _load() async {
    final sid = _current?['schoolId']?.toString();
    if (sid == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.rooms(sid);
      if (!mounted) return;
      setState(() {
        _rooms = list;
        _loading = false;
      });
      // 推流健康单独拉（较慢，先出列表再补状态）
      if (mounted) setState(() => _healthLoading = true);
      try {
        final h = await api.roomHealth(sid);
        if (!mounted) return;
        final list = ((h['rooms'] as List?) ?? const []);
        setState(() {
          _health = {
            for (final r in list)
              ((r as Map)['id']?.toString() ?? ''): r['streamOk'] == true,
          };
          _authError = h['authError']?.toString();
        });
      } catch (e) {
        // 推流状态失败只影响角标，不能把教室列表也丢掉
        if (mounted) setState(() => _authError = '$e');
      } finally {
        if (mounted) setState(() => _healthLoading = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _backToSchools() {
    setState(() {
      _rooms = null;
      _current = null;
    });
    _loadSchools();
  }

  @override
  Widget build(BuildContext context) {
    final inPicker = _schools != null || _current == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(inPicker ? '选择学校' : (_current?['schoolName']?.toString() ?? '教室')),
        leading: (!inPicker && _region)
            ? IconButton(
                tooltip: '返回学校列表',
                icon: const Icon(Icons.arrow_back),
                onPressed: _backToSchools,
              )
            : null,
        actions: [
          if (!inPicker && _region)
            IconButton(
              tooltip: '切换学校',
              onPressed: _backToSchools,
              icon: const Icon(Icons.swap_horiz),
            ),
          if (!inPicker)
            IconButton(
              tooltip: '按信号分组',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => QualityPage(
                    schoolId: (_current?['schoolId'] ?? '').toString(),
                    schoolName: _current?['schoolName']?.toString() ?? '学校',
                  ),
                ),
              ),
              icon: const Icon(Icons.grid_view_rounded),
            ),
          if (!inPicker) IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _body(inPicker),
    );
  }

  Widget _body(bool inPicker) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return _errorView();
    if (inPicker) return _schoolList();
    return _roomGrid();
  }

  Widget _errorView() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _current == null ? _loadSchools() : _load(),
                child: const Text('重试'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.of(context).pushAndRemoveUntil(
                  MaterialPageRoute(builder: (_) => const LoginPage()),
                  (route) => false,
                ),
                child: const Text('重新登录'),
              ),
            ],
          ),
        ),
      );

  Widget _schoolList() {
    final list = _schools ?? const [];
    if (list.isEmpty) return const Center(child: Text('没有可见学校'));
    return ListView.separated(
      itemCount: list.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final s = list[i];
        return ListTile(
          leading: const Icon(Icons.school_outlined),
          title: Text(s['name']?.toString() ?? ''),
          subtitle: Text(
            s['fullTreeName']?.toString() ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            setState(() {
              _current = {'schoolId': s['id'], 'schoolName': s['name']};
              _schools = null;
              _rooms = null;
            });
            _load();
          },
        );
      },
    );
  }

  Widget _roomGrid() {
    final all = _rooms ?? const [];
    final liveCount = all.where((r) => r['ifOnLive'] == true).length;
    final streamCount = all.where((r) => _health[r['id']?.toString()] == true).length;
    var rooms = all;
    if (_onlyLive) rooms = rooms.where((r) => r['ifOnLive'] == true).toList();
    if (_onlyStreaming) {
      rooms = rooms.where((r) => _health[r['id']?.toString()] == true).toList();
    }
    if (rooms.isEmpty) {
      return Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('没有教室数据', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  '学校 ID：${_current?['schoolId'] ?? '-'}\n'
                  '接口返回：${all.length} 间\n'
                  '客户端版本：v$kAppVersion\n'
                  '服务端：${AppState.settings.baseUrl}'
                  '${_error != null ? '\n错误：$_error' : ''}',
                  style: const TextStyle(fontSize: 11, height: 1.5),
                ),
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('重试', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
          if (_healthLoading)
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_authError != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('推流状态获取失败：$_authError',
                  style: const TextStyle(fontSize: 12)),
            ),
          _liveBar(all.length, liveCount, streamCount),
          Expanded(
            child: Center(
              child: Text(
                _onlyLive ? '当前没有正在直播的教室' : '该学校暂无录播设备',
                style: const TextStyle(color: Colors.grey),
              ),
            ),
          ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth > 1100 ? 4 : (c.maxWidth > 700 ? 3 : 2);
        return Column(
          children: [
            if (_healthLoading)
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_authError != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('推流状态获取失败：$_authError',
                  style: const TextStyle(fontSize: 12)),
            ),
          _liveBar(all.length, liveCount, streamCount),
            Expanded(
              child: GridView.builder(
          padding: const EdgeInsets.all(12),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            childAspectRatio: 1.6,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemCount: rooms.length,
          itemBuilder: (_, i) {
            final room = rooms[i];
            final live = room['ifOnLive'] == true;
            return Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => RoomPage(
                      room: room,
                      schoolId: (_current?['schoolId'] ?? '').toString(),
                    ),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            live ? Icons.videocam : Icons.videocam_off_outlined,
                            size: 16,
                            color: live ? Colors.green : Colors.grey,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            live ? '直播中' : '未开播',
                            style: TextStyle(fontSize: 11, color: live ? Colors.green : Colors.grey),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            _health[room['id']?.toString()] == true
                                ? Icons.sensors
                                : Icons.sensors_off,
                            size: 16,
                            color: _health[room['id']?.toString()] == true
                                ? Colors.blue
                                : Colors.grey,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _health[room['id']?.toString()] == true ? '推流正常' : '无推流',
                            style: TextStyle(
                              fontSize: 11,
                              color: _health[room['id']?.toString()] == true
                                  ? Colors.blue
                                  : Colors.grey,
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Text(
                        room['name']?.toString() ?? '未命名教室',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _liveBar(int total, int live, int streaming) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('共 $total 间 · 直播中 $live 间 · 推流正常 $streaming 间',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                FilterChip(
                  label: const Text('只看直播中', style: TextStyle(fontSize: 12)),
                  selected: _onlyLive,
                  onSelected: (v) => setState(() => _onlyLive = v),
                ),
                FilterChip(
                  label: const Text('只看推流正常', style: TextStyle(fontSize: 12)),
                  selected: _onlyStreaming,
                  onSelected: (v) => setState(() => _onlyStreaming = v),
                ),
              ],
            ),
          ],
        ),
      );
}
