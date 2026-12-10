import 'account_store.dart';
import 'api_client.dart';
import 'settings.dart';

/// 全局状态（简化版；正式版换 Riverpod/Provider）。
class AppState {
  static AppSettings settings = AppSettings(
    baseUrl: AppSettings.defaultBaseUrl,
    allowInsecureTls: true,
    accessToken: '',
  );

  static late ApiClient api;

  static Future<void> init() async {
    settings = await AppSettings.load();
    api = _build();
  }

  /// 退出登录：丢弃服务端会话并清空本机账号缓存。
  static Future<void> logout() async {
    try {
      await api.logout();
    } catch (_) {}
    await AccountStore.clear();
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
  }
}

/// 兼容旧引用。
ApiClient get api => AppState.api;
