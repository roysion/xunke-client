import 'dart:convert';

import 'package:http/http.dart' as http;

/// BFF 客户端：客户端只与自建 BFF 通信（HTTPS），
/// 平台 token 与模型/ASR 密钥都留在服务端。
class ApiClient {
  ApiClient({required this.baseUrl});

  final String baseUrl; // 例：https://bff.example.com:8443
  String? _session;

  Map<String, String> get _auth =>
      _session == null ? {} : {'Authorization': 'Bearer $_session'};

  bool get isLoggedIn => _session != null;

  /// 取验证码图片（返回字节 + captchaKey）。
  Future<(List<int>, String)> fetchCaptcha(String captchaKey) async {
    final res = await http.get(Uri.parse('$baseUrl/auth/captcha?key=$captchaKey'));
    if (res.statusCode != 200) {
      throw ApiException('取验证码失败：HTTP ${res.statusCode}');
    }
    final key = res.headers['x-captcha-key'] ?? captchaKey;
    return (res.bodyBytes, key);
  }

  /// 登录（BFF 内部完成 RSA 加密与三步换 token）。
  Future<Map<String, dynamic>> login({
    required String loginNo,
    required String password,
    required String captcha,
    required String captchaKey,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'loginNo': loginNo,
        'password': password,
        'captcha': captcha,
        'captchaKey': captchaKey,
      }),
    );
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw ApiException(body['error']?.toString() ?? '登录失败');
    }
    _session = body['session'] as String;
    return body;
  }

  /// 通用代理调用：path 为平台接口路径，例如 edu-live/public/recordEquipment/page
  Future<dynamic> get(String path, {Map<String, String>? query}) async {
    final uri = Uri.parse('$baseUrl/api/$path').replace(queryParameters: query);
    final res = await http.get(uri, headers: _auth);
    return _decode(res);
  }

  Future<dynamic> post(String path, Object body) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/$path'),
      headers: {'Content-Type': 'application/json', ..._auth},
      body: jsonEncode(body),
    );
    return _decode(res);
  }

  dynamic _decode(http.Response res) {
    if (res.statusCode == 401) throw ApiException('会话已失效，请重新登录');
    final text = utf8.decode(res.bodyBytes);
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      throw ApiException('响应解析失败：${text.substring(0, text.length ~/ 2)}');
    }
  }

  /// 教室列表（已验证可用，见 docs/07 §5.2）。
  Future<List<Map<String, dynamic>>> rooms(String schoolId) async {
    final r = await get('edu-live/public/recordEquipment/page',
        query: {'schoolId': schoolId, 'pageNum': '1', 'pageSize': '50'});
    if (r is Map && r['success'] == true && r['data'] is List) {
      return (r['data'] as List).cast<Map<String, dynamic>>();
    }
    throw ApiException((r is Map ? r['message'] : null)?.toString() ?? '获取教室失败');
  }

  /// 课堂分析：转写 → 六维评分报告。transcript 为空时用 BFF 样例。
  Future<Map<String, dynamic>> scoreLesson(Map<String, dynamic>? transcript) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/analysis/score'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode(transcript == null ? {'sample': true} : {'transcript': transcript}),
        )
        .timeout(const Duration(minutes: 5));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '分析失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 取某个教室当前直播的各路信号。
  ///
  /// 实测：`recordEquipment/stream` 用教室 id + schoolId=0（区域账号）；
  /// 返回 12=教师画面、13=学生区、20=电脑画面，均为 HLS（带 ticket）。
  Future<List<Map<String, dynamic>>> roomStreams(String equipmentId) async {
    final r = await get('edu-live/protect/recordEquipment/stream',
        query: {'recordEquipmentId': equipmentId, 'schoolId': '0'});
    if (r is Map && r['success'] == true && r['data'] is List) {
      return (r['data'] as List).cast<Map<String, dynamic>>();
    }
    throw ApiException((r is Map ? r['message'] : null)?.toString() ?? '获取直播流失败');
  }
}

class ApiException implements Exception {
  ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}
