import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'api_client.dart';
import 'download_overlay.dart';
import 'tips.dart';
import 'update_banner.dart';
import 'app_state.dart';

/// 自动升级：App 内下载安装包，再弹出系统"用其他应用打开"。
///
/// 不走浏览器：iOS 的 ipa / Android 的 apk 都需要交给侧载工具或系统安装器，
/// 所以下载完成后调用系统分享面板，由用户选择目标 App。
class Updater {
  Updater._();

  static int _cmp(String a, String b) {
    final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  static String _platformKey() {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'android';
      case TargetPlatform.iOS:
        return 'ios';
      case TargetPlatform.windows:
        return 'windows';
      default:
        return 'linux';
    }
  }

  static String _fileNameFor(String key, String version) {
    switch (key) {
      case 'android':
        return 'xunke-client-$version.apk';
      case 'ios':
        return 'xunke-client-$version.ipa';
      case 'windows':
        return 'xunke-client-$version-windows.zip';
      default:
        return 'xunke-client-$version-linux.deb';
    }
  }

  static Future<void> check(BuildContext context, {bool silent = true}) async {
    try {
      final latest = await AppState.api.latestApp();
      final version = latest['version']?.toString() ?? '';
      if (version.isEmpty || _cmp(version, kAppVersion) <= 0) {
        if (!silent && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已是最新版本')),
          );
        }
        return;
      }
      if (!context.mounted) return;
      final assets = (latest['assets'] as Map?)?.cast<String, dynamic>() ?? const {};
      final platforms = ((latest['platforms'] as List?) ?? const []).map((e) => e.toString()).toList();
      final key = _platformKey();
      final hasPackage = platforms.isEmpty ? assets[key] != null : platforms.contains(key);
      if (!hasPackage) {
        if (!silent && context.mounted) {
          showTip(context, '新版本 v$version 暂无本平台安装包', error: true);
        }
        return;
      }

      // 常驻提示条：点「升级」才进入下载浮窗
      UpdateBanner.show(
        context,
        version: version,
        current: kAppVersion,
        onUpgrade: () => _downloadAndShare(context, '', _fileNameFor(key, version)),
      );
      if (!silent && context.mounted) {
        showTip(context, '发现新版本 v$version');
      }
    } catch (_) {
      if (!silent && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('检查更新失败，请稍后再试')),
        );
      }
    }
  }

  static Future<void> _downloadAndShare(
      BuildContext context, String url, String fileName) async {
    DownloadOverlay.show(context);
    try {
      final path = await AppState.api.downloadAppPackage(
        _platformKey(),
        fileName,
        onProgress: DownloadOverlay.update,
      );
      DownloadOverlay.hide();
      if (!context.mounted) return;
      final sizeMb = (File(path).lengthSync() / 1048576).toStringAsFixed(1);

      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('安装包已下载'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$fileName（$sizeMb MB）',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              const Text(
                '文件已保存到「文件」App → 我的 iPhone → 在线巡课。\n'
                '点下面的按钮可把它交给 Sideloadly / AltStore 安装。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('知道了')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('用其他应用打开')),
          ],
        ),
      );
      if (go != true || !context.mounted) return;

      // 只分享文件本身：带上 text 会让 iOS 额外生成一条"纯文本"，
      // 分享面板就会出现「纯文本 + 文稿」两项，看起来像下错了。
      final box = context.findRenderObject() as RenderBox?;
      await Share.shareXFiles(
        [XFile(path, mimeType: 'application/octet-stream', name: fileName)],
        subject: fileName,
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      );
    } catch (e) {
      // 保留浮窗显示错误，3 秒后自动关闭
      DownloadOverlay.showError(_friendlyError(e));
      await Future.delayed(const Duration(seconds: 4));
      DownloadOverlay.hide();
    }
  }

  static String _friendlyError(Object e) {
    final text = e.toString();
    if (text.contains('401') || text.contains('会话')) {
      return '登录状态失效，请重新登录后再试';
    }
    if (text.contains('404')) return '服务器上还没有该安装包';
    if (text.contains('不是安装包')) return '下载内容异常，请稍后重试';
    return text.length > 80 ? text.substring(0, 80) : text;
  }

  /// 直接打开已下载目录（桌面端友好）
  static Future<void> openDownloaded(BuildContext context, String path) async {
    final dir = File(path).parent.path;
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('安装包位置：$dir')),
    );
  }
}
