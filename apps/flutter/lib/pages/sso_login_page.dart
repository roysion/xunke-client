import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../app_state.dart';
import 'home_page.dart';

/// 州教育云 SSO 登录（www.ynwsjy.cn，手机号 + 短信验证码）。
///
/// 平台已把默认登录方式切换为第三方 SSO：/edu-sso/ava/login →
/// 州教育云 OAuth → 回调 /edu-sso/ava/sso → 平台发放 token（写入 Cookie）。
///
/// 这里用内嵌 WebView 完成跳转，登录成功后从 Cookie 里取出平台 token，
/// 再交给 BFF 换成本 App 的会话（BFF 只保存 token，不接触用户密码）。
class SsoLoginPage extends StatefulWidget {
  const SsoLoginPage({super.key});

  @override
  State<SsoLoginPage> createState() => _SsoLoginPageState();
}

class _SsoLoginPageState extends State<SsoLoginPage> {
  WebViewController? _web;
  String? _ssoUrl;
  String? _error;
  bool _exchanging = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    setState(() {
      _error = null;
      _ssoUrl = null;
    });
    try {
      final url = await api.ssoUrl();
      if (!mounted) return;
      final c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) => _tryExtract(),
          ),
        )
        ..loadRequest(Uri.parse(url));
      setState(() {
        _ssoUrl = url;
        _web = c;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  /// 从 document.cookie / localStorage 里找平台 token（三段 JWT）
  Future<void> _tryExtract() async {
    if (_exchanging || _web == null) return;
    try {
      final js = await _web!.runJavaScriptReturningResult('''
        (function () {
          try {
            var out = [document.cookie || ''];
            try {
              for (var i = 0; i < localStorage.length; i++) {
                var k = localStorage.key(i);
                if (/token/i.test(k)) out.push(localStorage.getItem(k) || '');
              }
            } catch (e) {}
            return out.join(';');
          } catch (e) { return ''; }
        })()
      ''');
      final text = js.toString();
      String? jwt;
      for (final part in text.split(RegExp(r'[=;\s"]+'))) {
        final p = part.replaceAll("'", "").replaceAll(r'\\"', '');
        if (p.startsWith('eyJ') && p.split('.').length == 3) {
          jwt = p;
          break;
        }
      }
      if (jwt == null) return;

      _exchanging = true;
      if (mounted) setState(() {});
      final res = await api.ssoSession(jwt);
      final user = (res['user'] as Map).cast<String, dynamic>();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => HomePage(user: user)),
        (r) => false,
      );
    } catch (e) {
      if (!mounted) return;
      _exchanging = false;
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('州教育云登录'),
        actions: [
          IconButton(
            tooltip: '我已完成登录',
            onPressed: _tryExtract,
            icon: const Icon(Icons.check),
          ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _init, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : _web == null
              ? const Center(child: CircularProgressIndicator())
              : Stack(
                  children: [
                    WebViewWidget(controller: _web!),
                    if (_exchanging)
                      const ColoredBox(
                        color: Colors.black54,
                        child: Center(child: CircularProgressIndicator()),
                      ),
                  ],
                ),
    );
  }
}
