import 'package:flutter/material.dart';

import '../app_state.dart';
import 'quality_page.dart';
import 'room_page.dart';

/// 教室列表：先把"学校 → 教室"链路打通，区域/楼栋/楼层后续补。
class RoomsPage extends StatefulWidget {
  const RoomsPage({super.key, required this.user});

  final Map<String, dynamic> user;

  @override
  State<RoomsPage> createState() => _RoomsPageState();
}

class _RoomsPageState extends State<RoomsPage> {
  late List<Map<String, dynamic>> _relations;
  late Map<String, dynamic> _current;
  List<Map<String, dynamic>>? _rooms;
  List<Map<String, dynamic>>? _schools;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _relations = ((widget.user['relations'] as List?) ?? [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    _current = _relations.isNotEmpty
        ? _relations.first
        : {'schoolId': '0', 'schoolName': '全部学校'};
    // 区域账号（schoolId=0）没有具体学校，必须先选学校才能列教室
    if ((_current['schoolId']?.toString() ?? '0') == '0') {
      _loadSchools();
    } else {
      _load();
    }
  }

  Future<void> _loadSchools() async {
    setState(() {
      _loading = true;
      _error = null;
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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.rooms(_current['schoolId'] as String);
      if (!mounted) return;
      setState(() {
        _rooms = list;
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
        title: Text(_schools != null ? '选择学校' : (_current['schoolName']?.toString() ?? '教室')),
        actions: [
          if (_relations.length > 1)
            PopupMenuButton<Map<String, dynamic>>(
              icon: const Icon(Icons.swap_horiz),
              onSelected: (r) {
                setState(() => _current = r);
                _load();
              },
              itemBuilder: (_) => _relations
                  .map((r) => PopupMenuItem(value: r, child: Text(r['schoolName']?.toString() ?? '')))
                  .toList(),
            ),
          IconButton(
            tooltip: '按信号分组',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => QualityPage(
                  schoolId: _current['schoolId'] as String,
                  schoolName: _current['schoolName']?.toString() ?? '学校',
                ),
              ),
            ),
            icon: const Icon(Icons.grid_view_rounded),
          ),
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _body(),
    );
  }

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
          subtitle: Text(s['fullTreeName']?.toString() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            setState(() {
              _current = {'schoolId': s['id'], 'schoolName': s['name']};
              _schools = null;
            });
            _load();
          },
        );
      },
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_schools != null) return _schoolList();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final rooms = _rooms ?? const [];
    if (rooms.isEmpty) {
      return const Center(child: Text('该学校暂无录播设备'));
    }
    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth > 1100 ? 4 : (c.maxWidth > 700 ? 3 : 2);
        return GridView.builder(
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
                      schoolId: _current['schoolId'] as String,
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
                            size: 18,
                            color: live ? Colors.green : Colors.grey,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            live ? '直播中' : '未开播',
                            style: TextStyle(
                              fontSize: 12,
                              color: live ? Colors.green : Colors.grey,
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
        );
      },
    );
  }
}
