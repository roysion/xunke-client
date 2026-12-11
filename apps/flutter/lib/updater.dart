import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api_client.dart';
import 'app_state.dart';

/// 自动升级：比对版本号，有新版本时提示并打开对应安装包。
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
      final url = assets[_platformKey()]?.toString() ?? latest['page']?.toString();
      await showDialog<void>(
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
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('稍后')),
            FilledButton(
              onPressed: () async {
                Navigator.pop(ctx);
                if (url != null) {
                  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                }
              },
              child: const Text('去下载'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (!silent && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('检查更新失败，请稍后再试')),
        );
      }
    }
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
}
