import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'pages/login_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const XunkeApp());
}

class XunkeApp extends StatelessWidget {
  const XunkeApp({super.key});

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
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF1B6C4C),
        brightness: Brightness.dark,
      ),
      home: const LoginPage(),
    );
  }
}
