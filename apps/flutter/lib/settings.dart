import 'package:shared_preferences/shared_preferences.dart';

/// 应用设置：服务器地址与开发期证书策略。
///
/// 为什么要有它：iOS/Android 装到手机上时，`127.0.0.1` 指的是手机自己，
/// 必须让用户填真实的 BFF 地址（内网 IP 或域名）。
class AppSettings {
  AppSettings({required this.baseUrl, required this.allowInsecureTls, this.accessToken = ''});

  final String baseUrl;
  final bool allowInsecureTls;

  /// 访问口令覆盖（留空则用编译期内置口令）。
  final String accessToken;

  static const _kBaseUrl = 'bff_base_url';
  static const _kInsecure = 'bff_allow_insecure_tls';
  static const _kAccessToken = 'bff_access_token';

  static const defaultBaseUrl = 'https://127.0.0.1:8443';

  static Future<AppSettings> load() async {
    final p = await SharedPreferences.getInstance();
    return AppSettings(
      baseUrl: p.getString(_kBaseUrl) ?? defaultBaseUrl,
      allowInsecureTls: p.getBool(_kInsecure) ?? true,
      accessToken: p.getString(_kAccessToken) ?? '',
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kBaseUrl, baseUrl);
    await p.setBool(_kInsecure, allowInsecureTls);
    await p.setString(_kAccessToken, accessToken);
  }

  /// 是否已由用户配置过（首次启动进入设置页）。
  static Future<bool> isConfigured() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString(_kBaseUrl) ?? '').isNotEmpty;
  }

  AppSettings copyWith({String? baseUrl, bool? allowInsecureTls, String? accessToken}) => AppSettings(
        baseUrl: baseUrl ?? this.baseUrl,
        allowInsecureTls: allowInsecureTls ?? this.allowInsecureTls,
        accessToken: accessToken ?? this.accessToken,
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
