import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';

/// 保存截图：移动端进相册，桌面端进文档目录，并返回提示文案。
Future<String> saveImageBytes(Uint8List bytes, {String? name}) async {
  final fileName = name ?? 'xunke_${DateTime.now().millisecondsSinceEpoch}';
  if (defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android) {
    try {
      if (!await Gal.hasPermission(toAlbum: true)) {
        await Gal.requestPermission(toAlbum: true);
      }
      await Gal.putImageBytes(bytes, name: fileName, album: '巡课录制');
      return '已保存到相册「巡课录制」';
    } catch (_) {
      // 权限被拒时退回文档目录
    }
  }
  final dir = await getApplicationDocumentsDirectory();
  final f = File('${dir.path}/$fileName.jpg');
  await f.writeAsBytes(bytes);
  return '已保存到 ${f.path}';
}
