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
    api = ApiClient(
      baseUrl: settings.baseUrl,
      allowInsecureTls: settings.allowInsecureTls,
      accessToken: settings.accessToken,
    );
  }

  /// 更新服务器地址后重建客户端（会话失效，需重新登录）。
  static Future<void> updateServer({
    required String baseUrl,
    required bool insecure,
    String? accessToken,
  }) async {
    settings = settings.copyWith(
      baseUrl: baseUrl,
      allowInsecureTls: insecure,
      accessToken: accessToken,
    );
    await settings.save();
    api = ApiClient(
      baseUrl: baseUrl,
      allowInsecureTls: settings.allowInsecureTls,
      accessToken: settings.accessToken,
    );
  }
}

/// 兼容旧引用。
ApiClient get api => AppState.api;
