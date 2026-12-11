#!/usr/bin/env bash
# BFF 启动脚本：临时目录与包仓库都放在 /vol2，避免写满系统盘。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export TMPDIR="${TMPDIR:-/vol2/1014/AI开发/_tmp/run}"
mkdir -p "$TMPDIR"

TOKEN="$(cat "$ROOT/.tools/bff_token.txt")"
cd "$ROOT/server/bff"
exec env \
  IFLYTEK_APPID=7ae5f434 \
  IFLYTEK_APIKEY=378092285af97f423c02c5f748268c60 \
  IFLYTEK_APISECRET=MjE3ZTgzYWQ0NDNhN2E0ZjRhNTk1Zjc0 \
  SCORE_BIN="$ROOT/.tools/bin/xunke-score" \
  DEEPSEEK_KEY="$(cat "$ROOT/.tools/deepseek.key")" \
  RECORD_DIR="$ROOT/records" \
  PACKAGE_DIR="$ROOT/packages" \
  RECORD_MIN_FREE_GB=20 \
  RECORD_TARGET_FREE_GB=35 \
  RECORD_KEEP_HOURS=12 \
  BFF_PORT=8443 \
  BFF_CERT_SAN="IP:47.109.184.78,IP:10.50.125.61,IP:10.2.3.24" \
  BFF_ACCESS_TOKEN="$TOKEN" \
  node src/server.mjs
