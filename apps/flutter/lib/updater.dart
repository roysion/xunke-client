import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'api_client.dart';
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
      // 只提示"服务端确实有这个平台的包"，避免下载到不存在的东西
      final hasPackage = platforms.isEmpty ? assets[key] != null : platforms.contains(key);
      final url = hasPackage ? (assets[key]?.toString() ?? '/app/download?platform=$key') : null;

      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('发现新版本 v$version'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('当前版本 v$kAppVersion',
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 8),
                Text((latest['notes'] ?? '').toString(),
                    style: const TextStyle(fontSize: 12)),
                if (url == null) ...[
                  const SizedBox(height: 8),
                  const Text('当前平台暂无安装包',
                      style: TextStyle(fontSize: 12, color: Colors.orange)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('稍后')),
            if (url != null)
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('下载')),
          ],
        ),
      );
      if (go != true || url == null || !context.mounted) return;

      await _downloadAndShare(context, url, _fileNameFor(key, version));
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
    final progress = ValueNotifier<double>(0);
    final detail = ValueNotifier<String>('准备中…');

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('正在下载安装包'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, __) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: v == 0 ? null : v),
              const SizedBox(height: 10),
              ValueListenableBuilder<String>(
                valueListenable: detail,
                builder: (_, t, __) => Text(t, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
      ),
    );

    try {
      final path = await AppState.api.downloadAppPackage(
        _platformKey(),
        fileName,
        onProgress: (received, total) {
          final mb = received / 1048576;
          if (total > 0) {
            progress.value = received / total;
            detail.value = '${mb.toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB';
          } else {
            detail.value = '${mb.toStringAsFixed(1)} MB';
          }
        },
      );

      if (!context.mounted) return;
      Navigator.of(context, rootNavigator: true).pop(); // 关掉进度框

      // 弹出系统面板：由用户选择用哪个 App 打开（侧载工具/文件管理器）
      await Share.shareXFiles(
        [XFile(path)],
        subject: '在线巡课 $fileName',
        text: '下载完成，请选择用侧载工具或文件管理器打开',
      );
    } catch (e) {
      if (!context.mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('下载失败：$e')),
      );
    } finally {
      progress.dispose();
      detail.dispose();
    }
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
