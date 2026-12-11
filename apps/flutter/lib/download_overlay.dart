import 'package:flutter/material.dart';

/// 下载浮窗：不依赖对话框，避免"闪一下就消失"。
///
/// 用 OverlayEntry 常驻在界面上，只有成功或失败后才移除。
class DownloadOverlay {
  DownloadOverlay._();

  static final ValueNotifier<double> progress = ValueNotifier(0);
  static final ValueNotifier<String> detail = ValueNotifier('准备中…');
  static final ValueNotifier<bool> failed = ValueNotifier(false);
  static OverlayEntry? _entry;

  static void show(BuildContext context, {String title = '正在下载安装包'}) {
    if (_entry != null) return;
    progress.value = 0;
    detail.value = '准备中…';
    failed.value = false;

    final overlay = Overlay.of(context, rootOverlay: true);
    _entry = OverlayEntry(
      builder: (_) => Positioned(
        left: 16,
        right: 16,
        bottom: MediaQuery.of(context).padding.bottom + 24,
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ValueListenableBuilder<bool>(
                        valueListenable: failed,
                        builder: (_, bad, __) => Text(
                          bad ? '$title失败' : title,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: bad ? Colors.redAccent : null,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      ValueListenableBuilder<double>(
                        valueListenable: progress,
                        builder: (_, v, __) => ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: v <= 0 ? null : v,
                            minHeight: 6,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      ValueListenableBuilder<String>(
                        valueListenable: detail,
                        builder: (_, t, __) => Text(t,
                            style: const TextStyle(fontSize: 11, color: Colors.grey)),
                      ),
                    ],
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: failed,
                  builder: (_, bad, __) => bad
                      ? IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: hide,
                        )
                      : const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    overlay.insert(_entry!);
  }

  static void update(int received, int total) {
    final mb = received / 1048576;
    if (total > 0) {
      progress.value = received / total;
      detail.value = '${mb.toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB';
    } else {
      detail.value = '${mb.toStringAsFixed(1)} MB';
    }
  }

  static void showError(String message) {
    failed.value = true;
    detail.value = message;
  }

  static void hide() {
    _entry?.remove();
    _entry = null;
  }
}
