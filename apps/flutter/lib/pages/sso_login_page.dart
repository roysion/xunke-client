import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../app_state.dart';
import 'home_page.dart';

/// 州教育云 SSO 登录（www.ynwsjy.cn，手机号 + 短信验证码）。
///
/// 完整链路：
///   /edu-sso/ava/login
///     → 州教育云 OAuth 授权页（/#/empower）
///     → 若州平台已登录：用户点"同意" → 授权回调 /edu-sso/ava/sso?uuid=..&code=..
///     → 平台写 token Cookie，进入首页
///     → App 从 Cookie 取平台 token，交给 BFF 建会话
///
/// 几个坑（都来自州平台的实现）：
/// 1. 州平台本地登录态过期时，/empower 会直接 `push('/index?type=access')`，
///    丢掉 redirect_uri，于是只能看到首页/白屏、无法完成授权；
/// 2. 登录页登录成功后是 hash 路由跳转，WebView 不会触发 onPageFinished。
/// 所以这里轮询州平台登录态：没登录就跳去 /#/login，登录成功后重新发起 SSO；
/// 若授权失败退回 /#/index，同样判定为登录过期并跳登录页。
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
  bool _awaitingLogin = false;
  bool _sawEmpower = false;
  String _loginTokenSnapshot = '';
  Timer? _watch;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    if (!mounted) return;
    setState(() {
      _error = null;
      _awaitingLogin = false;
      _sawEmpower = false;
      _exchanging = false;
      _loginTokenSnapshot = '';
    });
    try {
      final url = await api.ssoUrl();
      if (!mounted) return;
      final c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (u) => _onPageFinished(u),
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

  Future<String> _stateToken() async {
    try {
      final r = await _web!.runJavaScriptReturningResult(
        '(function(){try{return localStorage.getItem("token")||""}catch(e){return ""}})()',
      );
      return r.toString().replaceAll('"', '').replaceAll("'", '').trim();
    } catch (_) {
      return '';
    }
  }

  /// 去州平台登录页；记录当前 token，用于识别"登录成功（token 变了）"
  Future<void> _goLogin(String snapshot) async {
    _awaitingLogin = true;
    _loginTokenSnapshot = snapshot;
    try {
      // 失效的旧 token 会让州平台登录页立刻跳回首页，先清掉才能显示登录表单
      if (snapshot.isNotEmpty) {
        await _web?.runJavaScript(
          'try{localStorage.removeItem("token")}catch(e){}',
        );
      }
      await _web?.runJavaScript(
        'window.location.href = "https://www.ynwsjy.cn/#/login"',
      );
    } catch (_) {}
  }

  void _startWatch() {
    _watch?.cancel();
    _watch = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted || _web == null || _exchanging) return;
      String urlStr = '';
      try {
        urlStr = (await _web!.currentUrl ?? '').toString();
      } catch (_) {}
      final uri = Uri.tryParse(urlStr);
      if (uri == null || !uri.host.endsWith('ynwsjy.cn')) return;

      final path = uri.fragment.split('?').first;
      if (path == '/empower') _sawEmpower = true;
      final token = await _stateToken();
      if (!mounted) return;

      if (_awaitingLogin) {
        // 登录成功：州平台 token 变了 → 重新发起 SSO（新的 uuid）
        if (token.isNotEmpty && token != _loginTokenSnapshot) {
          _awaitingLogin = false;
          _watch?.cancel();
          final sso = _ssoUrl;
          if (mounted) setState(() {});
          if (sso != null) {
            try {
              await _web!.loadRequest(Uri.parse(sso));
            } catch (_) {}
          }
        }
        return;
      }

      if (token.isEmpty) {
        // 没登录：授权页会退首页，直接去登录
        if (path != '/login') await _goLogin('');
      } else if (_sawEmpower && path == '/index') {
        // 有 token 却从授权页退回首页 = 登录态已失效，去重新登录
        await _goLogin(token);
      }
    });
  }

  Future<void> _onPageFinished(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || _web == null) return;

    if (uri.host.endsWith('ynwsjy.cn')) {
      _startWatch();
      return;
    }
    if (uri.host == '183.224.148.37') {
      _watch?.cancel();
      await _tryExtract();
    }
  }

  /// 从平台 Cookie 里找 token（三段 JWT）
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
      setState(() => _error = '登录失败：$e');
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
          IconButton(
            tooltip: '重新加载',
            onPressed: _init,
            icon: const Icon(Icons.refresh),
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
                    if (_awaitingLogin)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Material(
                          color: Colors.black87,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(
                              '请用手机号验证码登录州教育云，登录成功后会自动继续',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white, fontSize: 12),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
