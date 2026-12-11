import 'package:flutter/material.dart';

import '../app_state.dart';

/// 服务状态：可观测性入口，出问题时先看这里。
class StatusPage extends StatefulWidget {
  const StatusPage({super.key});

  @override
  State<StatusPage> createState() => _StatusPageState();
}

class _StatusPageState extends State<StatusPage> {
  Map<String, dynamic>? _s;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final s = await api.serverStatus();
      if (!mounted) return;
      setState(() => _s = s);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Widget _row(String k, String v, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            SizedBox(width: 120, child: Text(k, style: const TextStyle(fontSize: 13, color: Colors.grey))),
            Expanded(child: Text(v, style: TextStyle(fontSize: 13, color: color))),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final rec = (s?['records'] as Map?)?.cast<String, dynamic>() ?? const {};
    final storage = (s?['storage'] as Map?)?.cast<String, dynamic>() ?? const {};
    final errs = (s?['recentErrors'] as List?) ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('服务状态'),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
            )
          : s == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            _row('服务版本', '${s['version']}'),
                            _row('运行时长', '${((s['uptime_s'] as num?) ?? 0) ~/ 60} 分钟'),
                            _row('平台', '${s['platform']}'),
                            _row('语音转写', '${s['asr']} ${s['asrConfigured'] == true ? '已配置' : '未配置'}'),
                            _row('大模型', s['llmConfigured'] == true ? '已配置' : '未配置',
                                color: s['llmConfigured'] == true ? null : Colors.orange),
                            _row('评分引擎', s['scoreBin'] == true ? '就绪' : '缺失',
                                color: s['scoreBin'] == true ? null : Colors.red),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            _row('在线会话', '${s['sessions']} 个（${s['sessionMaxAge_h']} 小时过期）'),
                            _row('录制文件', '${rec['count']} 个 / ${rec['totalMb']}MB'),
                            _row('正在录制', '${rec['recording']} 路'),
                            _row('录制盘剩余', '${storage['freeGb'] ?? '-'} G'),
                            _row('清理策略',
                                '低于 ${storage['minFreeGb']}G 时清理到 ${storage['targetGb']}G'
                                '（${storage['keepHours']} 小时内不删）'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text('最近错误', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    if (errs.isEmpty)
                      const Text('无', style: TextStyle(fontSize: 12, color: Colors.grey))
                    else
                      ...errs.reversed.map((e) {
                        final m = (e as Map).cast<String, dynamic>();
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Text('${m['at']}  ${m['msg']}',
                              style: const TextStyle(fontSize: 11, color: Colors.redAccent)),
                        );
                      }),
                  ],
                ),
    );
  }
}
