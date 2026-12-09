import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_state.dart';
import 'rooms_page.dart';
import 'settings_page.dart';

/// 验证码结果（code + captchaKey）。
class CaptchaAnswer {
  const CaptchaAnswer(this.code, this.key);
  final String code;
  final String key;
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _account = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _account.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final answer = await showDialog<CaptchaAnswer>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _CaptchaDialog(),
    );
    if (answer == null) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await api.login(
        loginNo: _account.text.trim(),
        password: _password.text,
        captcha: answer.code,
        captchaKey: answer.key,
      );
      final user = (res['user'] as Map).cast<String, dynamic>();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => RoomsPage(user: user)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: IconButton(
                      tooltip: '服务器设置',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const SettingsPage()),
                      ),
                    ),
                  ),
                  const Icon(Icons.videocam_outlined, size: 56),
                  const SizedBox(height: 8),
                  Text(
                    '在线巡课',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 32),
                  TextField(
                    controller: _account,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: '账号',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    onSubmitted: (_) => _busy ? null : _login(),
                    decoration: const InputDecoration(
                      labelText: '密码',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    '服务器：${AppState.settings.baseUrl}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _busy ? null : _login,
                    child: _busy
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('登录'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 验证码弹层：图片由 BFF 透传。
/// 平台实测同一 captchaKey 可重试，因此输错无需强制换图。
class _CaptchaDialog extends StatefulWidget {
  const _CaptchaDialog();

  @override
  State<_CaptchaDialog> createState() => _CaptchaDialogState();
}

class _CaptchaDialogState extends State<_CaptchaDialog> {
  final _controller = TextEditingController();
  Uint8List? _image;
  String _key = '';
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final key = DateTime.now().millisecondsSinceEpoch.toString();
      final (bytes, realKey) = await api.fetchCaptcha(key);
      if (!mounted) return;
      setState(() {
        _image = Uint8List.fromList(bytes);
        _key = realKey;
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
    return AlertDialog(
      title: const Text('输入验证码'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_loading)
            const SizedBox(height: 64, child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            SizedBox(
              height: 64,
              width: 260,
              child: Center(
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ),
            )
          else if (_image != null)
            InkWell(
              onTap: _reload,
              child: Image.memory(_image!, height: 64, filterQuality: FilterQuality.high),
            ),
          TextButton.icon(
            onPressed: _loading ? null : _reload,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('换一张'),
          ),
          TextField(
            controller: _controller,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              hintText: '输入图片中的 4 位字符',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final code = _controller.text.trim();
            if (code.isEmpty) return;
            Navigator.pop(context, CaptchaAnswer(code, _key));
          },
          child: const Text('确定'),
        ),
      ],
    );
  }
}
