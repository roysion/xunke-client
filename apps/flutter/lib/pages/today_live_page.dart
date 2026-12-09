import 'package:flutter/material.dart';

import 'rooms_page.dart';

/// 今日直播列表（来自首页聚合）。
class TodayLivePage extends StatelessWidget {
  const TodayLivePage({super.key, required this.items, required this.title, this.onlyLive = false});

  final List<Map<String, dynamic>> items;
  final String title;
  final bool onlyLive;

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
                  onTap: it['schoolId'] == null
                      ? null
                      : () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => RoomsPage(
                                user: {
                                  'relations': [
                                    {
                                      'schoolId': it['schoolId'],
                                      'schoolName': it['school'],
                                    }
                                  ],
                                },
                              ),
                            ),
                          ),
                );
              },
            ),
    );
  }
}
