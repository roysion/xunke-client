import 'package:flutter/material.dart';

/// 新版本提示条：检测到新版本时常驻在底部，点「升级」进入下载浮窗。
///
/// 不用对话框：对话框会打断当前操作，而且容易被页面的路由变化顶掉。
class UpdateBanner {
  UpdateBanner._();

  static OverlayEntry? _entry;

  static bool get visible => _entry != null;

  static void show(
    BuildContext context, {
    required String version,
    required String current,
    required VoidCallback onUpgrade,
    VoidCallback? onLater,
  }) {
    if (_entry != null) return;
    final overlay = Overlay.of(context, rootOverlay: true);
    final scheme = Theme.of(context).colorScheme;

    _entry = OverlayEntry(
      builder: (_) => Positioned(
        left: 12,
        right: 12,
        bottom: MediaQuery.of(context).padding.bottom + 16,
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          color: scheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: Row(
              children: [
                Icon(Icons.system_update, size: 20, color: scheme.onPrimaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('发现新版本 v$version',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onPrimaryContainer,
                          )),
                      Text('当前 v$current，点击右侧升级',
                          style: TextStyle(fontSize: 11, color: scheme.onPrimaryContainer.withValues(alpha: 0.75))),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () {
                    hide();
                    onUpgrade();
                  },
                  child: const Text('升级'),
                ),
                IconButton(
                  tooltip: '稍后',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    hide();
                    onLater?.call();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    overlay.insert(_entry!);
  }

  static void hide() {
    _entry?.remove();
    _entry = null;
  }
}
