import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../account_store.dart';
import '../api_client.dart';
import '../app_state.dart';
import '../updater.dart';
import 'home_page.dart';
import 'sso_login_page.dart';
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
  bool _remember = true;
  String? _error;

  List<SavedAccount> _saved = const [];
  SavedAccount? _selected;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final saved = await AccountStore.load();
    final remember = await AccountStore.rememberEnabled();
    if (!mounted) return;
    setState(() {
      _saved = saved;
      _remember = remember;
      if (remember && saved.isNotEmpty) {
        _selected = saved.first;
        _account.text = saved.first.loginNo;
        _password.text = saved.first.password;
      }
    });
  }

  @override
  void dispose() {
    _account.dispose();
    _password.dispose();
    super.dispose();
  }

  void _pick(SavedAccount? a) {
    setState(() {
      _selected = a;
      if (a != null) {
        _account.text = a.loginNo;
        _password.text = a.password;
      }
    });
  }

  void _addAccount() {
    setState(() {
      _selected = null;
      _account.clear();
      _password.clear();
      _error = null;
    });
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
      if (_remember) {
        await AccountStore.save(SavedAccount(
          loginNo: _account.text.trim(),
          password: _password.text,
          name: user['name']?.toString(),
        ));
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => HomePage(user: user)),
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
                  Text('在线巡课', textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 24),

                  if (_saved.isNotEmpty) ...[
                    DropdownButtonFormField<SavedAccount>(
                      initialValue: _selected,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: '已保存的账户',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.people_outline),
                      ),
                      items: _saved
                          .map((a) => DropdownMenuItem(
                                value: a,
                                child: Text(
                                  '${a.loginNo}${a.name != null ? '（${a.name}）' : ''}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: _pick,
                    ),
                    const SizedBox(height: 12),
                  ],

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
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Switch(
                            value: _remember,
                            onChanged: (v) => setState(() => _remember = v),
                          ),
                          const Text('记住密码', style: TextStyle(fontSize: 13)),
                        ],
                      ),
                      TextButton.icon(
                        onPressed: _addAccount,
                        icon: const Icon(Icons.person_add_alt, size: 18),
                        label: const Text('添加账户'),
                      ),
                    ],
                  ),
                  Text(
                    '密码保存在本机（混淆存储），换人使用请先「添加账户」或关闭记住密码。',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  ),

                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],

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
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        if (defaultTargetPlatform == TargetPlatform.android ||
                            defaultTargetPlatform == TargetPlatform.iOS) {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const SsoLoginPage()),
                          );
                        } else {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('州教育云登录需要在手机端完成；桌面端可先用账号密码登录'),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.verified_user_outlined, size: 18),
                      label: const Text('州教育云登录（手机号验证码）'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '服务器：${AppState.settings.baseUrl}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  // 版本号可点击：登录前也能检查并升级
                  Center(
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => Updater.check(context, silent: false),
                      icon: const Icon(Icons.system_update_alt, size: 14, color: Colors.grey),
                      label: Text('v$kAppVersion',
                          style: const TextStyle(fontSize: 11, color: Colors.grey)),
                    ),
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
              height: 120,
              width: 280,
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
