import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';

/// BFF 客户端：客户端只与自建 BFF 通信（HTTPS）。
///
/// 服务器地址在运行时配置（见 `settings.dart`），支持开发期自签证书。
///
/// 访问口令内置在客户端：挡住公网扫描与陌生调用。
/// 注意这只是"提高门槛"，不是真正的安全边界（二进制可被逆向提取）。
/// 客户端版本（显示在登录页，便于确认装的是哪个包）。
const String kAppVersion = '0.66.0';

/// 访问口令由构建时注入（仓库已公开，绝不能写进源码）。
/// 本地调试：flutter run --dart-define=BFF_ACCESS_TOKEN=xxx
/// CI：使用仓库 Secret BFF_ACCESS_TOKEN。
const String kAccessToken = String.fromEnvironment('BFF_ACCESS_TOKEN');
class ApiClient {
  ApiClient({
    required this.baseUrl,
    this.allowInsecureTls = true,
    String? accessToken,
    this.deepseekKey = '',
    this.iflytekAppId = '',
    this.iflytekApiKey = '',
    this.iflytekApiSecret = '',
  })  : accessToken = (accessToken == null || accessToken.isEmpty) ? kAccessToken : accessToken,
        _http = _buildHttpClient(allowInsecureTls) {
    kStaticBaseUrl = baseUrl;
    kStaticAccessToken = this.accessToken;
  }

  /// 会话失效回调：由 AppState 注册，用于自动跳回登录页。
  static void Function()? onSessionExpired;

  /// 触发一次跳登录（防抖：短时间只跳一次）
  static int _lastExpireNav = 0;
  static void notifySessionExpired() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastExpireNav < 3000) return;
    _lastExpireNav = now;
    onSessionExpired?.call();
  }

  /// 供本地代理使用（同一进程内，非跨用户共享）
  static String kStaticBaseUrl = '';
  static String kStaticAccessToken = '';
  static String? kStaticSession;

  final String deepseekKey;
  final String iflytekAppId;
  final String iflytekApiKey;
  final String iflytekApiSecret;

  final String baseUrl;
  final bool allowInsecureTls;
  final String accessToken;
  final http.Client _http;

  String? _session;

  static http.Client _buildHttpClient(bool allowInsecure) {
    if (!allowInsecure) return _SessionAwareClient(http.Client());
    final inner = HttpClient()
      ..badCertificateCallback = ((cert, host, port) {
        return true;
      })
      ..connectionTimeout = const Duration(seconds: 15);
    return _SessionAwareClient(IOClient(inner));
  }

  Map<String, String> get _common => {
        'X-Access-Token': accessToken,
        if (deepseekKey.isNotEmpty) 'X-DeepSeek-Key': deepseekKey,
        if (iflytekAppId.isNotEmpty) 'X-IFlyTek-AppId': iflytekAppId,
        if (iflytekApiKey.isNotEmpty) 'X-IFlyTek-ApiKey': iflytekApiKey,
        if (iflytekApiSecret.isNotEmpty) 'X-IFlyTek-ApiSecret': iflytekApiSecret,
      };

  Map<String, String> get _auth =>
      _session == null ? _common : {..._common, 'Authorization': 'Bearer $_session'};

  bool get isLoggedIn => _session != null;

  /// 从本地存储恢复会话（App 冷启动）。
  void restoreSession(String? sid) {
    if (sid == null || sid.isEmpty) return;
    setSession(sid);
  }

  void setSession(String sid) {
    _session = sid;
    kStaticSession = sid;
  }

  void clearSession() {
    _session = null;
    kStaticSession = null;
  }

  /// 连通性检测：用于设置页的"测试连接"。
  ///
  /// 分两步：先探 /healthz（不带口令也可），再探 /auth/captcha 验证口令，
  /// 这样能区分"连不上服务器"和"口令不匹配"——两者表现都是失败，但原因完全不同。
  Future<String> ping() async {
    final health = await _http
        .get(Uri.parse('$baseUrl/healthz'), headers: _common)
        .timeout(const Duration(seconds: 10));
    if (health.statusCode != 200) throw ApiException('服务返回 HTTP ${health.statusCode}');
    final body = jsonDecode(utf8.decode(health.bodyBytes)) as Map<String, dynamic>;

    final probe = await _http
        .get(Uri.parse('$baseUrl/auth/captcha?key=0'), headers: _common)
        .timeout(const Duration(seconds: 15));
    if (probe.statusCode == 401) {
      throw ApiException(
        '服务可达，但访问口令不匹配（HTTP 401）。\n'
        '请安装 v$kAppVersion 及以上客户端，或在下方填写与服务端一致的口令。',
      );
    }
    return '服务在线 · 口令通过 · ASR=${body['asr']} · 引擎=${body['engine'] ?? '-'}';
  }

  Future<(List<int>, String)> fetchCaptcha(String captchaKey) async {
    final res = await _http
        .get(Uri.parse('$baseUrl/auth/captcha?key=$captchaKey'), headers: _common)
        .timeout(const Duration(seconds: 20));
    if (res.statusCode == 401) {
      throw ApiException('访问口令不匹配（HTTP 401）。请安装 v$kAppVersion 及以上客户端，'
          '或在「服务器设置 → 访问口令」中填写与服务端一致的口令。');
    }
    if (res.statusCode != 200) {
      throw ApiException('取验证码失败：HTTP ${res.statusCode}');
    }
    final key = res.headers['x-captcha-key'] ?? captchaKey;
    return (res.bodyBytes, key);
  }

  Future<Map<String, dynamic>> login({
    required String loginNo,
    required String password,
    required String captcha,
    required String captchaKey,
  }) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/auth/login'),
          headers: {'Content-Type': 'application/json', ..._common},
          body: jsonEncode({
            'loginNo': loginNo,
            'password': password,
            'captcha': captcha,
            'captchaKey': captchaKey,
          }),
        )
        .timeout(const Duration(seconds: 60));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw ApiException(body['error']?.toString() ?? '登录失败');
    }
    setSession(body['session'] as String);
    return body;
  }

  /// 州教育云：发送短信验证码
  Future<void> ssoSendSms(String mobile) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/auth/sso/sms/send'),
          headers: {'Content-Type': 'application/json', ..._common},
          body: jsonEncode({'mobile': mobile}),
        )
        .timeout(const Duration(seconds: 30));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    if (res.statusCode != 200) {
      throw ApiException(body['error']?.toString() ?? '发送验证码失败');
    }
  }

  /// 州教育云：手机号 + 验证码登录（BFF 完成州平台授权，返回本 App 会话）
  Future<Map<String, dynamic>> ssoSmsLogin({
    required String mobile,
    required String code,
  }) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/auth/sso/sms/login'),
          headers: {'Content-Type': 'application/json', ..._common},
          body: jsonEncode({'mobile': mobile, 'code': code}),
        )
        .timeout(const Duration(seconds: 60));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw ApiException(body['error']?.toString() ?? '登录失败');
    }
    setSession(body['session'] as String);
    return body;
  }

  /// 州教育云 SSO 登录起始地址
  Future<String> ssoUrl() async {
    final res = await _http
        .get(Uri.parse('$baseUrl/auth/sso/url'), headers: _common)
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    if (res.statusCode != 200) {
      throw ApiException(body['error']?.toString() ?? '获取 SSO 地址失败');
    }
    return (body['url'] ?? '').toString();
  }

  /// SSO 完成后，用平台 token 换取 BFF 会话
  Future<Map<String, dynamic>> ssoSession(String token) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/auth/sso/session'),
          headers: {'Content-Type': 'application/json', ..._common},
          body: jsonEncode({'token': token}),
        )
        .timeout(const Duration(seconds: 40));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw ApiException(body['error']?.toString() ?? 'SSO 登录失败');
    }
    setSession(body['session'] as String);
    return body;
  }

  Future<dynamic> get(String path, {Map<String, String>? query}) async {
    final uri = Uri.parse('$baseUrl/api/$path').replace(queryParameters: query);
    final res = await _http.get(uri, headers: _auth).timeout(const Duration(seconds: 60));
    return _decode(res);
  }

  Future<dynamic> post(String path, Object body) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/api/$path'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 60));
    return _decode(res);
  }

  /// 直接请求的统一入口：识别会话失效并抛出，交给全局跳转处理。
  Future<http.Response> _send(Future<http.Response> Function() run) async {
    final res = await run();
    if (res.statusCode == 401) {
      notifySessionExpired();
      throw SessionExpiredException('会话已失效，请重新登录');
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      // BFF 可能用 200 + {error:"会话无效"} 表达
      final text = utf8.decode(res.bodyBytes);
      if (text.contains('会话无效') || text.contains('会话已过期')) {
        notifySessionExpired();
        throw SessionExpiredException('会话已失效，请重新登录');
      }
    }
    return res;
  }

  dynamic _decode(http.Response res) {
    final text = utf8.decode(res.bodyBytes);

    if (res.statusCode == 401) {
      notifySessionExpired();
      throw SessionExpiredException('会话已失效，请重新登录');
    }
    if (text.isEmpty) return null;

    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw ApiException('响应解析失败');
    }

    // BFF 的会话错误
    if (decoded is Map && decoded['error'] != null) {
      final msg = decoded['error'].toString();
      if (msg.contains('会话无效') ||
          msg.contains('会话已失效') ||
          msg.contains('登录状态已失效') ||
          msg.contains('请重新登录')) {
        notifySessionExpired();
        throw SessionExpiredException(msg);
      }
    }
    // 平台令牌失效
    if (decoded is Map) {
      final code = decoded['code']?.toString();
      final msg = decoded['message']?.toString() ?? '';
      if (code == '-10000' || msg.contains('登录凭证失效') || msg.contains('重新登录')) {
        notifySessionExpired();
        throw SessionExpiredException(msg.isEmpty ? '登录已失效，请重新登录' : msg);
      }
    }
    return decoded;
  }

  /// 教室列表（含 ifOnLive 直播标记）。
  Future<List<Map<String, dynamic>>> rooms(String schoolId) async {
    final r = await get('edu-live/public/recordEquipment/page',
        query: {'schoolId': schoolId, 'pageNum': '1', 'pageSize': '100'});
    if (r is Map && r['success'] == true && r['data'] is List) {
      return (r['data'] as List).cast<Map<String, dynamic>>();
    }
    throw ApiException((r is Map ? r['message'] : null)?.toString() ?? '获取教室失败');
  }

  /// 首页聚合：学校数、今日场次、在播教室数。
  Future<Map<String, dynamic>> homeSummary({bool refresh = false}) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/home/summary').replace(queryParameters: {
            if (refresh) 'refresh': '1',
          }),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 120));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '获取首页数据失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 学校列表（区域账号需要先选学校）。
  /// 批量学校统计（教室数 + 推流正常数），一次最多 20 所
  Future<List<Map<String, dynamic>>> schoolsStats(List<String> ids) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/schools/stats').replace(queryParameters: {'ids': ids.join(',')}),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 240));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '获取学校统计失败');
    }
    return (((body as Map)['schools'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }

  /// 学校概览（含每所学校的教室数，服务端已按数量排序）
  Future<Map<String, dynamic>> schoolOverview() async {
    final res = await _http
        .get(Uri.parse('$baseUrl/schools/overview'), headers: _auth)
        .timeout(const Duration(seconds: 180));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '获取学校列表失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 学校列表：平台每页最多 100 条，必须翻页拉全（共 148 所，有设备的在第 2 页）。
  Future<List<Map<String, dynamic>>> schools({int pageSize = 100}) async {
    final all = <Map<String, dynamic>>[];
    var page = 1;
    while (page <= 20) {
      final r = await get('edu-basic/public/school/page',
          query: {'pageIndex': '$page', 'pageSize': '$pageSize'});
      final data = (r is Map && r['data'] is List) ? (r['data'] as List) : const [];
      all.addAll(data.cast<Map<String, dynamic>>());
      final total = ((r is Map ? r['query'] : null) as Map?)?['recordCount'];
      final recordCount = total is num ? total.toInt() : all.length;
      if (data.length < pageSize || all.length >= recordCount) break;
      page += 1;
    }
    return all;
  }


  /// 教室内各教室的推流健康（能否拉到流）。
  Future<Map<String, dynamic>> roomHealth(String schoolId, {bool refresh = false}) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/rooms/health').replace(queryParameters: {
            'schoolId': schoolId,
            if (refresh) 'refresh': '1',
          }),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 180));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '获取推流状态失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 某个教室各路信号的画面健康（YAVG 判黑屏）。
  Future<List<Map<String, dynamic>>> roomSignals(String equipmentId) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/rooms/signals').replace(queryParameters: {'id': equipmentId}),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 120));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '信号探测失败');
    }
    return ((body as Map)['signals'] as List).cast<Map<String, dynamic>>();
  }

  /// 上传 Excel 量表 → 解析为规范 JSON。
  Future<Map<String, dynamic>> parseRubric(List<int> bytes) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/rubric/parse'),
          headers: {'Content-Type': 'application/octet-stream', ..._auth},
          body: bytes,
        )
        .timeout(const Duration(seconds: 60));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '量表解析失败');
    }
    return ((body as Map)['rubric'] as Map).cast<String, dynamic>();
  }

  /// 报告 AI 对话。
  Future<String> chatReport({
    required Map<String, dynamic> transcript,
    required String question,
    Map<String, dynamic>? metrics,
  }) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/chat/report'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({'transcript': transcript, 'question': question, 'metrics': metrics ?? {}}),
        )
        .timeout(const Duration(minutes: 2));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '对话失败');
    }
    return ((body as Map)['answer'] ?? '').toString();
  }

  /// 触发录制清理
  Future<Map<String, dynamic>> cleanupRecords() async {
    final res = await _http
        .post(Uri.parse('$baseUrl/record/cleanup'), headers: _auth)
        .timeout(const Duration(seconds: 60));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) throw ApiException('清理失败');
    return (body as Map).cast<String, dynamic>();
  }

  /// 录制详情（含打点与转写）
  Future<Map<String, dynamic>> recordDetail(String id) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/record/detail').replace(queryParameters: {'id': id}),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 30));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) throw ApiException((body as Map)['error']?.toString() ?? '获取失败');
    return (body as Map).cast<String, dynamic>();
  }

  /// 检查最新版本
  Future<Map<String, dynamic>> latestApp() async {
    final res = await _http
        .get(Uri.parse('$baseUrl/app/latest'), headers: _common)
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) throw ApiException((body as Map)['error']?.toString() ?? '检查更新失败');
    return (body as Map).cast<String, dynamic>();
  }

  /// 服务状态
  Future<Map<String, dynamic>> serverStatus() async {
    final res = await _http
        .get(Uri.parse('$baseUrl/status'), headers: _auth)
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) throw ApiException((body as Map)['error']?.toString() ?? '获取状态失败');
    return (body as Map).cast<String, dynamic>();
  }

  /// 退出登录（丢弃服务端会话）
  Future<void> logout() async {
    try {
      await _http
          .post(Uri.parse('$baseUrl/auth/logout'), headers: _auth)
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  /// 裁剪片段
  Future<String> clipRecord(String name, int start, int end) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/record/clip'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({'name': name, 'start': start, 'end': end}),
        )
        .timeout(const Duration(minutes: 5));
    if (res.statusCode != 200) {
      throw ApiException('分段失败：${res.statusCode}');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return (body['name'] ?? '').toString();
  }

  /// 直播合成截图（三画面拼一张）
  Future<List<int>> roomSnapshot(String equipmentId, String schoolId) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/rooms/snapshot').replace(queryParameters: {
            'id': equipmentId,
            'schoolId': schoolId,
          }),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 90));
    if (res.statusCode != 200) {
      throw ApiException('截图失败：${res.statusCode}');
    }
    return res.bodyBytes;
  }

  /// 取流诊断：平台各接口的原始返回
  Future<Map<String, dynamic>> probeRoom(String id, {String schoolId = '0'}) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/rooms/probe').replace(queryParameters: {'id': id, 'schoolId': schoolId}),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 120));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) throw ApiException((body as Map)['error']?.toString() ?? '诊断失败');
    return (body as Map).cast<String, dynamic>();
  }

  /// 录制合成截图（按任务 id，兼容三文件与合成单文件）
  Future<List<int>> recordSnapshotAt(String id, int at) async {
    final res = await _http
      .get(
        Uri.parse('$baseUrl/record/snapshot3').replace(queryParameters: {
          'id': id,
          'at': '$at',
        }),
        headers: _auth,
      )
      .timeout(const Duration(seconds: 90));
    if (res.statusCode != 200) {
      throw ApiException('截图失败：${res.statusCode}');
    }
    return res.bodyBytes;
  }

  /// 下载录制文件到本地（带进度），用于"先下载再播放"避免网络流式卡顿。
  Future<String> downloadRecording(
    String fileName, {
    void Function(int received, int total)? onProgress,
  }) async {
    final url = '$baseUrl/record/file?name=${Uri.encodeComponent(fileName)}';
    return downloadUpdate(url, fileName, onProgress: onProgress);
  }

  /// 下载升级包（走自建 BFF 中转，文件名与类型由服务端保证）。
  Future<String> downloadAppPackage(
    String platform,
    String fileName, {
    void Function(int received, int total)? onProgress,
  }) =>
      downloadUpdate(
        Uri.parse('$baseUrl/app/download').replace(queryParameters: {'platform': platform}).toString(),
        fileName,
        onProgress: onProgress,
      );

  /// 下载升级包到本地文件（带进度，容忍自签证书）。
  Future<String> downloadUpdate(
    String url,
    String fileName, {
    void Function(int received, int total)? onProgress,
  }) async {
    final client = HttpClient();
    client.badCertificateCallback = (cert, host, port) => true;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'xunke-client/$kAppVersion');
      req.headers.set('X-Access-Token', accessToken);
      final sid = _session;
      if (sid != null) req.headers.set('Authorization', 'Bearer $sid');
      final res = await req.close();
      if (res.statusCode != 200) {
        throw ApiException('下载失败：HTTP ${res.statusCode}');
      }
      final total = res.contentLength;
      final dir = await _updateDir();
      final file = File('${dir.path}/$fileName');
      final sink = file.openWrite();
      var received = 0;
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.close();

      // 校验：避免把错误页/文本当成安装包保存（此前 iOS 下载到的是文本）
      final head = await file.openRead(0, 8).first;
      final isZip = head.length >= 2 && head[0] == 0x50 && head[1] == 0x4B;
      final isDeb = head.length >= 8 && String.fromCharCodes(head.take(8)) == '!<arch>\n';
      if (!isZip && !isDeb) {
        final text = String.fromCharCodes(head.take(4));
        try {
          await file.delete();
        } catch (_) {}
        throw ApiException('下载内容不是安装包（开头：$text），请稍后重试');
      }
      if (received < 1024 * 100) {
        try {
          await file.delete();
        } catch (_) {}
        throw ApiException('安装包过小（${received ~/ 1024}KB），可能下载不完整');
      }
      return file.path;
    } finally {
      client.close(force: true);
    }
  }

  Future<Directory> _updateDir() async {
    // 放在文档根目录：iOS 开启 UIFileSharingEnabled 后可在「文件」App 里看到并手动安装
    final dir = await getApplicationDocumentsDirectory();
    return dir;
  }

  /// 删除录制
  Future<void> deleteRecord(String id) async {
    await _http
        .post(
          Uri.parse('$baseUrl/record/delete'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({'id': id}),
        )
        .timeout(const Duration(seconds: 30));
  }

  /// 下载录制文件（走本客户端，能容忍自签证书）
  Future<List<int>> downloadRecord(String fileName) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/record/file').replace(queryParameters: {'name': fileName}),
          headers: _auth,
        )
        .timeout(const Duration(minutes: 10));
    if (res.statusCode != 200) {
      throw ApiException('下载失败：${res.statusCode}');
    }
    return res.bodyBytes;
  }

  /// 录制文件地址
  Uri recordFileUri(String name) =>
      Uri.parse('$baseUrl/record/file').replace(queryParameters: {'name': name});

  /// 录制打点
  Future<void> markRecord(String id, String label) async {
    await _http
        .post(
          Uri.parse('$baseUrl/record/mark'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({'id': id, 'label': label}),
        )
        .timeout(const Duration(seconds: 15));
  }

  /// 录制文件播放地址（带访问口令，供 video_player 使用）
  Map<String, String> get streamHeaders => _common;

  /// 录制过程中的实时字幕与阶段评分。
  Future<Map<String, dynamic>> recordLive(String id) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/record/live').replace(queryParameters: {'id': id}),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '获取录制状态失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 打开教室：查状态 → 必要时启动直播 → 取流（与移动端网页一致）。
  Future<Map<String, dynamic>> openRoom(String equipmentId, {String schoolId = '0'}) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/rooms/open').replace(queryParameters: {
            'id': equipmentId,
            'schoolId': schoolId,
          }),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 90));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '打开教室失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 教室各路信号（12 教师 / 13 学生 / 20 电脑）。
  Future<List<Map<String, dynamic>>> roomStreams(String equipmentId) async {
    final r = await get('edu-live/protect/recordEquipment/stream',
        query: {'recordEquipmentId': equipmentId, 'schoolId': '0'});
    if (r is Map && r['success'] == true && r['data'] is List) {
      return (r['data'] as List).cast<Map<String, dynamic>>();
    }
    throw ApiException((r is Map ? r['message'] : null)?.toString() ?? '获取直播流失败');
  }

  /// 信号质量分组（3/2/1/0 路正常）。
  Future<List<Map<String, dynamic>>> roomQuality(
    String schoolId, {
    bool refresh = false,
    List<String>? ids,
  }) async {
    final res = await _http
        .get(
          Uri.parse('$baseUrl/rooms/quality').replace(queryParameters: {
            'schoolId': schoolId,
            if (refresh) 'refresh': '1',
            if (ids != null && ids.isNotEmpty) 'ids': ids.join(','),
          }),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 180));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '探测失败');
    }
    return ((body as Map)['rooms'] as List).cast<Map<String, dynamic>>();
  }

  /// 上传音频做转写（服务端分块 + 失败块隔离）。
  Future<Map<String, dynamic>> transcribe(List<int> audio, {String fileName = 'lesson.wav'}) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/asr/transcribe?fileName=$fileName'),
          headers: {'Content-Type': 'audio/wav', ..._auth},
          body: audio,
        )
        .timeout(const Duration(minutes: 10));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '转写失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  /// 服务端录制：开始
  Future<Map<String, dynamic>> startRecord(
    String url,
    String name, {
    List<Map<String, dynamic>>? urls,
    int maxSeconds = 6 * 3600, // 长时间课堂录制（默认 6 小时）
  }) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/record/start'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({
            'url': url,
            'name': name,
            'maxSeconds': maxSeconds,
            if (urls != null) 'urls': urls,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '开始录制失败');
    }
    return (body as Map).cast<String, dynamic>();
  }

  Future<void> stopRecord(String id) async {
    await _http
        .post(
          Uri.parse('$baseUrl/record/stop'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({'id': id}),
        )
        .timeout(const Duration(seconds: 20));
  }

  Future<List<Map<String, dynamic>>> records() async {
    final res = await _http
        .get(Uri.parse('$baseUrl/record/list'), headers: _auth)
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return ((body['items'] as List?) ?? const []).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> scoreLesson(
    Map<String, dynamic>? transcript, {
    Map<String, dynamic>? rubric,
  }) async {
    final res = await _http
        .post(
          Uri.parse('$baseUrl/analysis/score'),
          headers: {'Content-Type': 'application/json', ..._auth},
          body: jsonEncode({
            if (transcript == null) 'sample': true else 'transcript': transcript,
            if (rubric != null) 'rubric': rubric,
          }),
        )
        .timeout(const Duration(minutes: 5));
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode != 200) {
      throw ApiException((body as Map)['error']?.toString() ?? '分析失败');
    }
    return (body as Map).cast<String, dynamic>();
  }
}

/// 会话失效：上层据此跳登录页。
class SessionExpiredException extends ApiException {
  SessionExpiredException(String message) : super(message);
}

class ApiException implements Exception {
  ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 所有 HTTP 请求的统一出口：一旦发现 401 就触发"回登录页"。
///
/// 放在客户端层而不是逐个接口判断，是因为直接调用 _http 的方法有 30 多处，
/// 逐个判断必然漏。
class _SessionAwareClient extends http.BaseClient {
  _SessionAwareClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = await _inner.send(request);
    // 登录/验证码相关的 401 属于"凭据错误"，不是会话失效，
    // 否则登录失败会把自己踢回登录页，形成循环。
    final p = request.url.path;
    final isAuthCall = p.contains('/auth/');
    if (res.statusCode == 401 && !isAuthCall) {
      ApiClient.notifySessionExpired();
    }
    return res;
  }

  @override
  void close() => _inner.close();
}
