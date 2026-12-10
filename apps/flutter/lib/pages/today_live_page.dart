import 'package:flutter/material.dart';

import '../app_state.dart';
import 'room_page.dart';
import 'rooms_page.dart';

/// 今日直播列表（来自首页聚合）。
class TodayLivePage extends StatelessWidget {
  const TodayLivePage({
    super.key,
    required this.items,
    required this.title,
    this.onlyLive = false,
    this.liveRooms = const [],
  });

  final List<Map<String, dynamic>> items;
  final String title;
  final bool onlyLive;

  /// 当前在播教室明细（用于点直播项直接进教室）
  final List<Map<String, dynamic>> liveRooms;

  /// 在播明细里没有时，到该校教室列表里按名称再找一次（名称可能需要忽略空白）
  Future<Map<String, dynamic>?> _resolveBySchool(Map<String, dynamic> it) async {
    final sid = it['schoolId']?.toString();
    final name = it['room']?.toString();
    if (sid == null || name == null) return null;
    try {
      final rooms = await api.rooms(sid);
      String norm(String s) => s.replaceAll(RegExp(r'\s+'), '');
      final target = rooms.where((r) => norm(r['name']?.toString() ?? '') == norm(name)).toList();
      if (target.isEmpty) return null;
      return {
        'equipmentId': target.first['id'],
        'room': target.first['name'],
        'schoolId': sid,
      };
    } catch (_) {
      return null;
    }
  }

  /// 按教室名匹配在播设备，匹配上就直接进教室页
  Map<String, dynamic>? _matchRoom(Map<String, dynamic> it) {
    final name = it['room']?.toString();
    for (final r in liveRooms) {
      if (r['room']?.toString() == name && r['schoolId']?.toString() == it['schoolId']?.toString()) {
        return r;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final list = onlyLive ? items.where((e) => e['state'] == 1).toList() : items;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: list.isEmpty
          ? const Center(child: Text('暂无数据', style: TextStyle(color: Colors.grey)))
          : ListView.separated(
              itemCount: list.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final it = list[i];
                final live = it['state'] == 1;
                return ListTile(
                  leading: Icon(
                    live ? Icons.sensors : Icons.check_circle_outline,
                    color: live ? Colors.green : Colors.grey,
                  ),
                  title: Text(it['room']?.toString() ?? ''),
                  subtitle: Text(
                    '${it['school'] ?? ''} · ${it['subject'] ?? ''} · '
                    '${(it['start'] ?? '').toString()} → ${(it['end'] ?? '').toString().substring(11)}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Text(
                    it['stateText']?.toString() ?? '',
                    style: TextStyle(fontSize: 11, color: live ? Colors.green : Colors.grey),
                  ),
                  onTap: () async {
                    final matched = _matchRoom(it) ?? await _resolveBySchool(it);
                    if (matched != null) {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => RoomPage(
                            room: {
                              'id': matched['equipmentId'],
                              'name': matched['room'],
                              'ifOnLive': true,
                            },
                            schoolId: matched['schoolId']?.toString() ?? '0',
                          ),
                        ),
                      );
                      return;
                    }
                    if (it['schoolId'] == null) return;
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => RoomsPage(
                          user: {
                            'relations': [
                              {'schoolId': it['schoolId'], 'schoolName': it['school']},
                            ],
                          },
                        ),
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}
