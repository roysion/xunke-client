import 'package:flutter/material.dart';

/// 统一的轻提示。
///
/// 坑：带 action 的 SnackBar 在系统开启"无障碍/减弱动态效果"时**不会自动消失**，
/// 会一直挂在底部。这里显式指定时长并加关闭按钮，保证任何环境下都会自己走。
void showTip(
  BuildContext context,
  String text, {
  String? actionLabel,
  VoidCallback? onAction,
  Duration duration = const Duration(seconds: 4),
  bool error = false,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      duration: duration,
      behavior: SnackBarBehavior.floating,
      showCloseIcon: true,
      closeIconColor: Colors.white70,
      backgroundColor: error ? Colors.red.shade700 : null,
      action: (actionLabel != null && onAction != null)
          ? SnackBarAction(label: actionLabel, onPressed: onAction)
          : null,
    ),
  );
}
