import 'dart:async';
import 'dart:io';

import 'api_client.dart';

/// 本地回环代理：把 BFF 的录制文件以明文 http 暴露给系统播放器。
///
/// 为什么需要它：
///   1. 服务端是自签证书，AVPlayer/ExoPlayer 直连会报证书错误；
///   2. 直连也无法复用我们"忽略证书"的 http 客户端；
///   3. 走本机 http 后，播放器可以按 Range 拖动、边下边播，不用整包下载。
class LocalProxy {
  LocalProxy._();

  static HttpServer? _server;
  static int _port = 0;

  static int get port => _port;
  static bool get running => _server != null;

  static Future<void> ensureStarted() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _port = server.port;
    server.listen(_handle);
  }

  /// 录制文件的本地可播地址。
  /// 路径刻意带上 .mp4：AVPlayer 依赖扩展名推断容器类型，
  /// 用 /rec?name=... 这种无扩展名 URL 会报 "Could not connect to the server"。
  static Future<Uri> recordUri(String fileName) async {
    await ensureStarted();
    final safe = fileName.replaceAll('/', '_');
    return Uri.parse('http://127.0.0.1:$_port/rec/${Uri.encodeComponent(safe)}');
  }

  static Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;
      if (path.startsWith('/rec/')) {
        await _proxyRecord(req);
      } else if (path == '/snap') {
        await _proxySnapshot(req);
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    } catch (e) {
      try {
        req.response.statusCode = 500;
        req.response.write('$e');
        await req.response.close();
      } catch (_) {}
    }
  }

  static Future<void> _proxyRecord(HttpRequest req) async {
    // 从路径里取文件名（已带 .mp4）
    var name = Uri.decodeComponent(req.uri.path.replaceFirst('/rec/', ''));
    if (name.isEmpty) name = req.uri.queryParameters['name'] ?? '';
    final client = HttpClient();
    client.badCertificateCallback = (cert, host, port) => true;
    try {
      final target = Uri.parse('${ApiClient.kStaticBaseUrl}/record/file?name=${Uri.encodeComponent(name)}');
      final out = await client.openUrl('GET', target);
      out.headers.set('X-Access-Token', ApiClient.kStaticAccessToken);
      final sid = ApiClient.kStaticSession;
      if (sid != null) out.headers.set('Authorization', 'Bearer $sid');
      final range = req.headers.value('range');
      if (range != null) out.headers.set('Range', range);

      final upstream = await out.close();
      req.response.statusCode = upstream.statusCode;
      for (final h in ['content-type', 'content-length', 'content-range', 'accept-ranges']) {
        final v = upstream.headers.value(h);
        if (v != null) req.response.headers.set(h, v);
      }
      // 系统播放器频繁 seek，禁止缓存
      req.response.headers.set('Cache-Control', 'no-store');
      await upstream.pipe(req.response);
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _proxySnapshot(HttpRequest req) async {
    final name = req.uri.queryParameters['name'] ?? '';
    final at = req.uri.queryParameters['at'] ?? '0';
    final client = HttpClient();
    client.badCertificateCallback = (cert, host, port) => true;
    try {
      final target = Uri.parse(
          '${ApiClient.kStaticBaseUrl}/record/snapshot?name=${Uri.encodeComponent(name)}&at=$at');
      final out = await client.openUrl('GET', target);
      out.headers.set('X-Access-Token', ApiClient.kStaticAccessToken);
      final sid = ApiClient.kStaticSession;
      if (sid != null) out.headers.set('Authorization', 'Bearer $sid');
      final upstream = await out.close();
      req.response.statusCode = upstream.statusCode;
      final ct = upstream.headers.value('content-type');
      if (ct != null) req.response.headers.set('content-type', ct);
      await upstream.pipe(req.response);
    } finally {
      client.close(force: true);
    }
  }
}
