import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'app_state.dart';
import 'audio_focus.dart';
import 'pages/login_page.dart';
import 'updater.dart';
import 'pages/login_page.dart';
import 'pages/settings_page.dart';
import 'settings.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppState.init();
  runApp(const XunkeApp());
}

class XunkeApp extends StatefulWidget {
  const XunkeApp({super.key});

  @override
  State<XunkeApp> createState() => _XunkeAppState();
}

class _XunkeAppState extends State<XunkeApp> {
  // 仍是默认地址 = 用户没配过，直接进设置页，避免对着 127.0.0.1 登录失败。
  late bool _needSetup = AppState.settings.baseUrl == AppSettings.defaultBaseUrl;

  @override
  void initState() {
    super.initState();
    // 启动 3 秒后静默检查更新（不阻塞界面；测试环境跳过，避免挂起定时器）
    final inTest = Platform.environment['FLUTTER_TEST'] == 'true';
    if (!inTest) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _updateTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) Updater.check(context);
        });
      });
    }
  }

  Timer? _updateTimer;

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  void _onConfigured() => setState(() => _needSetup = false);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '在线巡课',
      navigatorKey: AppState.navigatorKey,
      navigatorObservers: [_PauseAudioObserver()],
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF1B6C4C),
        visualDensity: VisualDensity.adaptivePlatformDensity,
      ),
      home: _needSetup
          ? SettingsPage(isFirstRun: true, onDone: _onConfigured)
          : const LoginPage(),
    );
  }
}

/// 任何页面压栈都先暂停正在播放的声音（直播间/录制回放都适用）。
class _PauseAudioObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // 只有真正的整页跳转才暂停；底部弹窗（切换教室、录制等）不应打断直播声音
    if (route is PageRoute) AudioFocus.pauseAll();
    super.didPush(route, previousRoute);
  }
}
