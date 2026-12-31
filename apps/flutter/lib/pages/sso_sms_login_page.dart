import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_client.dart';
import '../app_state.dart';
import 'home_page.dart';

/// 州教育云登录（手机号 + 短信验证码）。
///
/// 不走内嵌 WebView：州平台的登录/授权网页在 WebView 里会白屏。
/// 这里直接由 BFF 调用州平台同一组接口：
///   发送验证码 → 短信登录 → 换取授权 code → 回调平台拿 token → 建会话。
class SsoSmsLoginPage extends StatefulWidget {
  const SsoSmsLoginPage({super.key});

  @override
  State<SsoSmsLoginPage> createState() => _SsoSmsLoginPageState();
}

class _SsoSmsLoginPageState extends State<SsoSmsLoginPage> {
  final _mobile = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  bool _sending = false;
  int _countdown = 0;
  String? _error;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _mobile.dispose();
    _code.dispose();
    super.dispose();
  }

  bool get _validMobile => RegExp(r'^1[3-9]\d{9}$').hasMatch(_mobile.text.trim());

  Future<void> _sendCode() async {
    if (_sending || _countdown > 0) return;
    if (!_validMobile) {
      setState(() => _error = '请输入正确的手机号');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await api.ssoSendSms(_mobile.text.trim());
      if (!mounted) return;
      setState(() => _countdown = 60);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() {
          _countdown -= 1;
          if (_countdown <= 0) t.cancel();
        });
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _login() async {
    if (_busy) return;
    if (!_validMobile) {
      setState(() => _error = '请输入正确的手机号');
      return;
    }
    if (_code.text.trim().isEmpty) {
      setState(() => _error = '请输入验证码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await api.ssoSmsLogin(
        mobile: _mobile.text.trim(),
        code: _code.text.trim(),
      );
      final user = (res['user'] as Map).cast<String, dynamic>();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => HomePage(user: user)),
        (r) => false,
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
      appBar: AppBar(title: const Text('州教育云登录')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '使用州教育云注册手机号登录',
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _mobile,
                  keyboardType: TextInputType.phone,
                  maxLength: 11,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: '手机号',
                    counterText: '',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _code,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: const InputDecoration(
                          labelText: '验证码',
                          counterText: '',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      height: 56,
                      child: OutlinedButton(
                        onPressed: (_sending || _countdown > 0) ? null : _sendCode,
                        child: Text(
                          _countdown > 0
                              ? '${_countdown}s'
                              : (_sending ? '发送中…' : '获取验证码'),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      _error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _busy ? null : _login,
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('登录'),
                ),
                const SizedBox(height: 16),
                const Text(
                  '登录即表示你已完成州教育云的短信验证；账号密码仍可在上一页用「账号密码」方式登录。',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
