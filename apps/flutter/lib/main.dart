import 'package:flutter/material.dart';

import 'app_state.dart';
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

  void _onConfigured() => setState(() => _needSetup = false);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '在线巡课',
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
