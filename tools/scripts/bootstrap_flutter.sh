#!/usr/bin/env bash
# 生成 Flutter 工程骨架（需已安装 Flutter SDK）。
set -euo pipefail
cd "$(dirname "$0")/../../apps"
if [ -f flutter/pubspec.yaml ]; then
  echo "apps/flutter 已存在，跳过生成"; exit 0
fi
command -v flutter >/dev/null || { echo "未找到 flutter，请先安装 Flutter SDK"; exit 1; }
flutter create \
  --org cn.edu.xunke \
  --project-name xunke_client \
  --platforms=windows,android,ios,linux \
  --description "在线巡课客户端" \
  flutter
echo "完成：apps/flutter"
