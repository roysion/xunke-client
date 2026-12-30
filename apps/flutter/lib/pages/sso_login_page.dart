import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../api_client.dart';
import '../app_state.dart';
import 'home_page.dart';

/// 省级 SSO 登录（www.ynwsjy.cn，手机号 + 短信验证码）。
///
/// 平台已把默认登录方式切换为第三方 SSO：/edu-sso/ava/login →
/// 省教育云 OAuth → 回调 /edu-sso/ava/sso → 平台发放 token（写入 Cookie）。
///
/// 这里用内嵌 WebView 完成跳转，登录成功后从 Cookie 里取出平台 token，
/// 再交给 BFF 换成本 App 的会话（BFF 只保存 token，不接触用户密码）。
class SsoLoginPage extends StatefulWidget {
  const SsoLoginPage({super.key});

  @override
  State<SsoLoginPage> createState() => _SsoLoginPageState();
}

class _SsoLoginPageState extends State<SsoLoginPage> {
  InAppWebViewController? _web;
  String? _ssoUrl;
  String? _error;
  bool _exchanging = false;
  String _status = '正在打开登录页…';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final url = await api.ssoUrl();
      if (!mounted) return;
      setState(() => _ssoUrl = url);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  /// 从 Cookie 里找平台 token（三段的 JWT）
  Future<void> _tryExtract() async {
    if (_exchanging) return;
    final url = _ssoUrl;
    if (url == null) return;
    try {
      final origin = Uri.parse(url);
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri('${origin.scheme}://${origin.host}:${origin.port}'),
      );
      String? jwt;
      for (final c in cookies) {
        final v = c.value;
        if (v != null && v.split('.').length == 3 && v.startsWith('eyJ')) {
          jwt = v;
          break;
        }
      }
      // 兜底：有些环境下 token 写在 localStorage 或可读 cookie 里
      if (jwt == null) {
        try {
          final js = await _web?.evaluateJavascript(source: """
            (function(){
              try {
                const out = [];
                out.push(document.cookie || '');
                for (let i=0;i<localStorage.length;i++){
                  const k = localStorage.key(i);
                  if (/token/i.test(k)) out.push(localStorage.getItem(k)||'');
                }
                return out.join(';');
              } catch(e) { return ''; }
            })()
          """);
          final text = js?.toString() ?? '';
          for (final part in text.split(RegExp(r'[=;\s"]+'))) {
            if (part.startsWith('eyJ') && part.split('.').length == 3) {
              jwt = part;
              break;
            }
          }
        } catch (_) {}
      }
      if (jwt == null) return;

      _exchanging = true;
      if (mounted) setState(() => _status = '正在建立会话…');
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
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('省教育云登录'),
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
                    FilledButton(
                      onPressed: () {
                        setState(() => _error = null);
                        _init();
                      },
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            )
          : _ssoUrl == null
              ? const Center(child: CircularProgressIndicator())
              : Stack(
                  children: [
                    InAppWebView(
                      initialUrlRequest: URLRequest(url: WebUri(_ssoUrl!)),
                      initialSettings: InAppWebViewSettings(
                        javaScriptEnabled: true,
                        sharedCookiesEnabled: true,
                        thirdPartyCookiesEnabled: true,
                        supportZoom: false,
                      ),
                      onWebViewCreated: (c) => _web = c,
                      onLoadStop: (_, __) => _tryExtract(),
                      onUpdateVisitedHistory: (_, __, ___) => _tryExtract(),
                    ),
                    if (_exchanging)
                      ColoredBox(
                        color: Colors.black54,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 10),
                              Text(_status,
                                  style: const TextStyle(color: Colors.white)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
