import 'package:flutter/material.dart';

import '../api_client.dart';
import '../app_state.dart';
import '../settings.dart';
import 'login_page.dart';
import '../cache_manager.dart';
import '../updater.dart';
import 'status_page.dart';

/// 服务器设置：地址/端口可改 + 连通性测试 + 自签证书开关。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.isFirstRun = false, this.onDone});

  final bool isFirstRun;
  final VoidCallback? onDone;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _url =
      TextEditingController(text: AppState.settings.baseUrl);
  late bool _insecure = AppState.settings.allowInsecureTls;
  late final TextEditingController _token =
      TextEditingController(text: AppState.settings.accessToken);
  late final TextEditingController _deepseek =
      TextEditingController(text: AppState.settings.deepseekKey);
  late final TextEditingController _iflyApp =
      TextEditingController(text: AppState.settings.iflytekAppId);
  late final TextEditingController _iflyKey =
      TextEditingController(text: AppState.settings.iflytekApiKey);
  late final TextEditingController _iflySec =
      TextEditingController(text: AppState.settings.iflytekApiSecret);
  bool _testing = false;
  String? _testResult;
  bool _testOk = false;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    _deepseek.dispose();
    _iflyApp.dispose();
    _iflyKey.dispose();
    _iflySec.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final url = AppSettings.normalize(_url.text);
      final client = ApiClient(
        baseUrl: url,
        allowInsecureTls: _insecure,
        accessToken: _token.text.trim(),
      );
      final msg = await client.ping();
      setState(() {
        _testOk = true;
        _testResult = msg;
        _testing = false;
      });
    } catch (e) {
      setState(() {
        _testOk = false;
        _testResult = '连接失败：$e';
        _testing = false;
      });
    }
  }

  Future<void> _save() async {
    final url = AppSettings.normalize(_url.text);
    if (url.isEmpty) {
      setState(() {
        _testOk = false;
        _testResult = '请填写服务器地址';
      });
      return;
    }
    await AppState.updateServer(
      baseUrl: url,
      insecure: _insecure,
      accessToken: _token.text.trim(),
      deepseekKey: _deepseek.text.trim(),
      iflytekAppId: _iflyApp.text.trim(),
      iflytekApiKey: _iflyKey.text.trim(),
      iflytekApiSecret: _iflySec.text.trim(),
    );
    if (!mounted) return;
    if (widget.onDone != null) {
      widget.onDone!();
    } else {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isFirstRun ? '连接设置' : '服务器设置'),
        automaticallyImplyLeading: !widget.isFirstRun,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (widget.isFirstRun)
            const Padding(
              padding: EdgeInsets.only(bottom: 16),
              child: Text(
                '首次使用请填写巡课服务的地址。\n例如 https://192.168.1.10:8443 或 https://bff.example.com',
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
            ),
          TextField(
            controller: _url,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '服务器地址（含端口）',
              hintText: 'https://192.168.1.10:8443',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            value: _insecure,
            onChanged: (v) => setState(() => _insecure = v),
            title: const Text('允许自签证书'),
            subtitle: const Text('自建 BFF 默认用自签证书，关闭后需配置受信任证书', style: TextStyle(fontSize: 12)),
            contentPadding: EdgeInsets.zero,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _token,
            obscureText: true,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '访问口令（高级）',
              hintText: '留空则使用客户端内置口令',
              helperText: '服务端换了口令时才需要填这里',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          const Text('模型 API（留空则用服务端配置）',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          const SizedBox(height: 8),
          TextField(
            controller: _deepseek,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'DeepSeek API Key',
              hintText: 'sk-...（用于量表分析）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _iflyApp,
            decoration: const InputDecoration(
              labelText: '讯飞 APPID',
              hintText: '用于语音转写',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _iflyKey,
            obscureText: true,
            decoration: const InputDecoration(labelText: '讯飞 APIKey', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _iflySec,
            obscureText: true,
            decoration: const InputDecoration(labelText: '讯飞 APISecret', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('清理缓存'),
            subtitle: const Text('清除临时文件与图片缓存，设置和账号保留'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final freed = await CacheManager.clearCache();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已清理 ${(freed / 1048576).toStringAsFixed(1)} MB')),
              );
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.system_update_alt),
            title: const Text('检查更新'),
            subtitle: Text('当前版本 v$kAppVersion'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Updater.check(context, silent: false),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.monitor_heart_outlined),
            title: const Text('服务状态'),
            subtitle: const Text('会话、录制、密钥配置与最近错误'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const StatusPage()),
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.logout, color: Colors.redAccent),
            title: const Text('退出登录', style: TextStyle(color: Colors.redAccent)),
            onTap: () async {
              await AppState.logout();
              if (!context.mounted) return;
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const LoginPage()),
                (r) => false,
              );
            },
          ),
          const Divider(),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _testing ? null : _test,
                  icon: _testing
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_tethering),
                  label: const Text('测试连接'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _save,
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存'),
                ),
              ),
            ],
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _testOk
                    ? Colors.green.withValues(alpha: 0.12)
                    : Theme.of(context).colorScheme.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                (_testOk ? '✅ ' : '❌ ') + _testResult!,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
