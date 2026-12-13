import 'dart:io';

import 'package:flutter/material.dart';

import 'account_store.dart';
import 'cache_manager.dart';
import 'pages/login_page.dart';
import 'api_client.dart';
import 'settings.dart';

/// 全局状态（简化版；正式版换 Riverpod/Provider）。
class AppState {
  /// 全局导航键：会话失效时用它跳回登录页
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  static AppSettings settings = AppSettings(
    baseUrl: AppSettings.defaultBaseUrl,
    allowInsecureTls: true,
    accessToken: '',
  );

  static late ApiClient api;

  static Future<void> init() async {
    // 升级后首次启动：清缓存，保留设置与配置（测试环境跳过）
    final inTest = Platform.environment['FLUTTER_TEST'] == 'true';
    if (inTest) {
      // 测试里没有 path_provider 实现，直接跳过
    } else
    try {
      final upgraded = await CacheManager.onVersionChange();
      if (upgraded) {
        // ignore: avoid_print
        print('已升级到 $kAppVersion，缓存已清理（设置保留）');
      }
    } catch (_) {}
    settings = await AppSettings.load();
    api = _build();
    ApiClient.onSessionExpired = () {
      handleSessionExpired();
    };
  }

  /// 退出登录：丢弃服务端会话并清空本机账号缓存。
  static Future<void> logout() async {
    try {
      await api.logout();
    } catch (_) {}
    await AccountStore.clear();
  }

  /// 会话失效：清会话并跳登录页。
  ///
  /// 注意：**不清已保存的账号密码**——用户回来登录时要能自动预填。
  static bool _redirecting = false;

  static Future<void> handleSessionExpired() async {
    if (_redirecting) return;
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    _redirecting = true;
    try {
      try {
        await api.logout();
      } catch (_) {}
      api.clearSession();
      nav.pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginPage()),
        (r) => false,
      );
    } finally {
      // 给导航留出时间，避免并发请求重复跳转
      Future.delayed(const Duration(seconds: 2), () => _redirecting = false);
    }
  }

  static ApiClient _build() => ApiClient(
        baseUrl: settings.baseUrl,
        allowInsecureTls: settings.allowInsecureTls,
        accessToken: settings.accessToken,
        deepseekKey: settings.deepseekKey,
        iflytekAppId: settings.iflytekAppId,
        iflytekApiKey: settings.iflytekApiKey,
        iflytekApiSecret: settings.iflytekApiSecret,
      );

  /// 更新服务器地址后重建客户端（会话失效，需重新登录）。
  static Future<void> updateServer({
    required String baseUrl,
    required bool insecure,
    String? accessToken,
    String? deepseekKey,
    String? iflytekAppId,
    String? iflytekApiKey,
    String? iflytekApiSecret,
  }) async {
    settings = settings.copyWith(
      baseUrl: baseUrl,
      allowInsecureTls: insecure,
      accessToken: accessToken,
      deepseekKey: deepseekKey,
      iflytekAppId: iflytekAppId,
      iflytekApiKey: iflytekApiKey,
      iflytekApiSecret: iflytekApiSecret,
    );
    await settings.save();
    api = _build();
    ApiClient.onSessionExpired = () {
      handleSessionExpired();
    };
  }
}

/// 兼容旧引用。
ApiClient get api => AppState.api;
