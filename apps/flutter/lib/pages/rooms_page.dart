import 'package:flutter/material.dart';

import '../widgets/marquee_text.dart';

import '../api_client.dart';
import '../app_state.dart';
import '../room_health_cache.dart';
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
  /// 单选的过滤条件：直播中 / 推流正常 / 推流不正常
  String? _filter; // 'live' | 'streaming' | 'noStream' | null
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

  bool _showEmptySchools = false;
  int _schoolsWithRooms = 0;
  int _streamingSchools = 0;
  final Map<String, Map<String, dynamic>> _schoolStats = {};
  int _loadedStats = 0;

  /// 先出学校列表（快），再按显示顺序逐个补推流/教室数（慢）
  Future<void> _loadSchools() async {
    setState(() {
      _loading = true;
      _error = null;
      _schools = null;
      _schoolStats.clear();
      _loadedStats = 0;
    });
    try {
      final list = await api.schools();
      if (!mounted) return;
      setState(() {
        _schools = list;
        _loading = false;
      });
      _loadSchoolStats(list);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 教室数多的排前面；还没探测到的保持在后面（按原顺序）
  void _resortSchools() {
    final list = _schools;
    if (list == null) return;
    int roomsOf(Map<String, dynamic> s) {
      final st = _schoolStats[s['id']?.toString()];
      if (st == null) return -1; // 未知排最后
      return (st['rooms'] as num?)?.toInt() ?? 0;
    }
    list.sort((a, b) {
      final ra = roomsOf(a);
      final rb = roomsOf(b);
      if (ra != rb) return rb.compareTo(ra);
      return (a['name']?.toString() ?? '').compareTo(b['name']?.toString() ?? '');
    });
  }

  /// 分批拉取学校统计（每批 10 所，服务端并发处理），每批到达后按教室数排序
  Future<void> _loadSchoolStats(List<Map<String, dynamic>> schools) async {
    const batchSize = 10;
    final ids = schools.map((s) => s['id']?.toString() ?? '').where((e) => e.isNotEmpty).toList();

    for (var i = 0; i < ids.length; i += batchSize) {
      if (!mounted) return;
      final batch = ids.sublist(i, (i + batchSize).clamp(0, ids.length));
      try {
        final stats = await AppState.api.schoolsStats(batch);
        if (!mounted) return;
        setState(() {
          for (final st in stats) {
            _schoolStats[st['id']?.toString() ?? ''] = {
              'rooms': (st['rooms'] as num?)?.toInt() ?? 0,
              'streamOk': (st['streamOk'] as num?)?.toInt() ?? 0,
            };
            _loadedStats += 1;
          }
          _resortSchools();
        });
      } catch (_) {
        if (mounted) setState(() => _loadedStats += batch.length);
      }
    }

    if (!mounted) return;
    setState(() {
      _resortSchools();
      _schoolsWithRooms = _schoolStats.values
          .where((v) => ((v['rooms'] as num?)?.toInt() ?? 0) > 0)
          .length;
      _streamingSchools = _schoolStats.values
          .where((v) => ((v['streamOk'] as num?)?.toInt() ?? 0) > 0)
          .length;
    });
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
      // 推流健康：30 分钟内复用缓存，避免每次进列表都全村探测
      final cached = RoomHealthCache.get(sid);
      if (cached.isNotEmpty) {
        setState(() {
          _health = cached;
          _authError = RoomHealthCache.authError(sid);
        });
      }
      if (mounted) setState(() => _healthLoading = !RoomHealthCache.isFresh(sid));
      try {
        final map = await RoomHealthCache.ensure(sid);
        if (!mounted) return;
        setState(() {
          _health = map;
          _authError = RoomHealthCache.authError(sid);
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
        title: MarqueeText(
          inPicker ? '选择学校' : (_current?['schoolName']?.toString() ?? '教室'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        bottom: inPicker && (_schools?.isNotEmpty ?? false)
            ? PreferredSize(
                preferredSize: const Size.fromHeight(58),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_loadedStats < (_schools?.length ?? 0))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: LinearProgressIndicator(
                            value: (_schools?.isEmpty ?? true)
                                ? null
                                : _loadedStats / _schools!.length,
                            minHeight: 2,
                          ),
                        ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            _loadedStats < (_schools?.length ?? 0)
                                ? '正在获取推流情况 $_loadedStats/${_schools?.length ?? 0}'
                                : '有教室 $_schoolsWithRooms 所 · 推流正常 $_streamingSchools 所',
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                          const SizedBox(width: 12),
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: const Text('含无教室的学校', style: TextStyle(fontSize: 11)),
                        selected: _showEmptySchools,
                        onSelected: (v) => setState(() => _showEmptySchools = v),
                      ),
                        ],
                      ),
                    ],
                  ),
                ),
              )
            : null,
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
          if (!inPicker)
            IconButton(
              tooltip: '刷新（会重新探测推流）',
              onPressed: () {
                RoomHealthCache.clear(_current?['schoolId']?.toString());
                _load();
              },
              icon: const Icon(Icons.refresh),
            ),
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
    final all = _schools ?? const <Map<String, dynamic>>[];
    final list = _showEmptySchools
        ? all
        : all.where((s) {
            final st = _schoolStats[s['id']?.toString()];
            if (st == null) return true; // 还没探测到的先保留，避免列表跳动
            return ((st['rooms'] as num?)?.toInt() ?? 0) > 0;
          }).toList();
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
            _schoolStats[s['id']?.toString()] == null
                ? '正在获取推流情况…'
                : '推流正常 ${(_schoolStats[s['id']?.toString()]!['streamOk'] as num?)?.toInt() ?? 0} 间'
                    ' · 共 ${(_schoolStats[s['id']?.toString()]!['rooms'] as num?)?.toInt() ?? 0} 间',
            style: const TextStyle(fontSize: 12),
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
    switch (_filter) {
      case 'live':
        rooms = rooms.where((r) => r['ifOnLive'] == true).toList();
      case 'streaming':
        rooms = rooms.where((r) => _health[r['id']?.toString()] == true).toList();
      case 'noStream':
        rooms = rooms.where((r) => _health[r['id']?.toString()] == false).toList();
    }
    if (rooms.isEmpty) {
      final filtered = all.isNotEmpty; // 有教室但被筛掉了
      return Column(
        children: [
          if (!filtered)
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                switch (_filter) {
                  'live' => '当前没有正在直播的教室',
                  'streaming' => '当前没有推流正常的教室',
                  'noStream' => '当前没有推流异常的教室',
                  _ => '该学校暂无录播设备',
                },
                style: const TextStyle(color: Colors.grey),
              ),
                  if (filtered)
                    TextButton.icon(
                      onPressed: () => setState(() => _filter = null),
                      icon: const Icon(Icons.filter_alt_off, size: 16),
                      label: const Text('清除筛选', style: TextStyle(fontSize: 12)),
                    ),
                ],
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
                for (final f in const [
                  ('live', '只看直播中'),
                  ('streaming', '只看推流正常'),
                  ('noStream', '只看推流不正常'),
                ])
                  FilterChip(
                    label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                    selected: _filter == f.$1,
                    onSelected: (v) => setState(() => _filter = v ? f.$1 : null),
                  ),
              ],
            ),
          ],
        ),
      );
}
