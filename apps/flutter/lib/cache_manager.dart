import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// 缓存管理：
/// - 每次版本变化（升级后首次启动）自动清空缓存目录
/// - 但**保留**设置、服务器地址、账号、模型密钥、报告历史（都是 SharedPreferences 数据）
class CacheManager {
  CacheManager._();

  static const _kLastVersion = 'last_app_version';

  /// 版本变化时清理缓存；返回是否发生了清理。
  static Future<bool> onVersionChange() async {
    final p = await SharedPreferences.getInstance();
    final last = p.getString(_kLastVersion);
    if (last == kAppVersion) return false;
    await clearCache();
    await p.setString(_kLastVersion, kAppVersion);
    return last != null; // 首次安装不算"升级"
  }

  /// 清缓存：临时目录 + 图片缓存。设置与本地数据不受影响。
  static Future<int> clearCache() async {
    var freed = 0;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    try {
      final dir = await getTemporaryDirectory();
      freed += await _purge(dir);
    } catch (_) {}
    try {
      final cache = await getApplicationCacheDirectory();
      freed += await _purge(cache);
    } catch (_) {}
    return freed;
  }

  static Future<int> _purge(Directory dir) async {
    var freed = 0;
    if (!await dir.exists()) return 0;
    await for (final e in dir.list(followLinks: false)) {
      try {
        if (e is File) {
          freed += await e.length();
          await e.delete();
        } else if (e is Directory) {
          freed += await _dirSize(e);
          await e.delete(recursive: true);
        }
      } catch (_) {}
    }
    return freed;
  }

  static Future<int> _dirSize(Directory d) async {
    var total = 0;
    try {
      await for (final e in d.list(recursive: true, followLinks: false)) {
        if (e is File) total += await e.length();
      }
    } catch (_) {}
    return total;
  }

  /// 当前缓存占用（给设置页显示）
  static Future<int> cacheSize() async {
    var total = 0;
    try {
      total += await _dirSize(await getTemporaryDirectory());
    } catch (_) {}
    return total;
  }
}
