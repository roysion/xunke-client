import 'package:shared_preferences/shared_preferences.dart';

/// 应用设置：服务器地址与开发期证书策略。
///
/// 为什么要有它：iOS/Android 装到手机上时，`127.0.0.1` 指的是手机自己，
/// 必须让用户填真实的 BFF 地址（内网 IP 或域名）。
class AppSettings {
  AppSettings({
    required this.baseUrl,
    required this.allowInsecureTls,
    this.accessToken = '',
    this.deepseekKey = '',
    this.iflytekAppId = '',
    this.iflytekApiKey = '',
    this.iflytekApiSecret = '',
  });

  final String baseUrl;
  final bool allowInsecureTls;

  /// 访问口令覆盖（留空则用编译期内置口令）。
  final String accessToken;

  /// 模型密钥（留空则用服务端配置）。放在客户端意味着会随请求发到 BFF。
  final String deepseekKey;
  final String iflytekAppId;
  final String iflytekApiKey;
  final String iflytekApiSecret;

  static const _kBaseUrl = 'bff_base_url';
  static const _kInsecure = 'bff_allow_insecure_tls';
  static const _kAccessToken = 'bff_access_token';
  static const _kDeepseek = 'model_deepseek_key';
  static const _kIflyApp = 'model_iflytek_appid';
  static const _kIflyKey = 'model_iflytek_apikey';
  static const _kIflySec = 'model_iflytek_apisecret';

  static const defaultBaseUrl = 'https://127.0.0.1:8443';

  static Future<AppSettings> load() async {
    final p = await SharedPreferences.getInstance();
    return AppSettings(
      baseUrl: p.getString(_kBaseUrl) ?? defaultBaseUrl,
      allowInsecureTls: p.getBool(_kInsecure) ?? true,
      accessToken: p.getString(_kAccessToken) ?? '',
      deepseekKey: p.getString(_kDeepseek) ?? '',
      iflytekAppId: p.getString(_kIflyApp) ?? '',
      iflytekApiKey: p.getString(_kIflyKey) ?? '',
      iflytekApiSecret: p.getString(_kIflySec) ?? '',
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kBaseUrl, baseUrl);
    await p.setBool(_kInsecure, allowInsecureTls);
    await p.setString(_kAccessToken, accessToken);
    await p.setString(_kDeepseek, deepseekKey);
    await p.setString(_kIflyApp, iflytekAppId);
    await p.setString(_kIflyKey, iflytekApiKey);
    await p.setString(_kIflySec, iflytekApiSecret);
  }

  /// 是否已由用户配置过（首次启动进入设置页）。
  static Future<bool> isConfigured() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString(_kBaseUrl) ?? '').isNotEmpty;
  }

  AppSettings copyWith({
    String? baseUrl,
    bool? allowInsecureTls,
    String? accessToken,
    String? deepseekKey,
    String? iflytekAppId,
    String? iflytekApiKey,
    String? iflytekApiSecret,
  }) =>
      AppSettings(
        baseUrl: baseUrl ?? this.baseUrl,
        allowInsecureTls: allowInsecureTls ?? this.allowInsecureTls,
        accessToken: accessToken ?? this.accessToken,
        deepseekKey: deepseekKey ?? this.deepseekKey,
        iflytekAppId: iflytekAppId ?? this.iflytekAppId,
        iflytekApiKey: iflytekApiKey ?? this.iflytekApiKey,
        iflytekApiSecret: iflytekApiSecret ?? this.iflytekApiSecret,
      );

  /// 规范化用户输入：允许只填 `192.168.1.10:8443`，自动补 https://。
  static String normalize(String input) {
    var s = input.trim();
    if (s.isEmpty) return s;
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }
}
