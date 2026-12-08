# Flutter 客户端（四端共用）

当前仅占位：Flutter SDK 就绪后执行脚手架脚本生成工程。

```bash
tools/scripts/bootstrap_flutter.sh
```

## 选型要点

| 关注点 | 方案 |
|---|---|
| 播放 | `media_kit`（libmpv）——同一内核支持 FLV/HLS/RTMP |
| 录制 | 复用播放连接 + ffmpeg `-c copy`（见 `core/crates/recorder`） |
| 核心逻辑 | Rust（`xunke-*` crates）经 `flutter_rust_bridge` 暴露 |
| 麒麟 | Linux desktop（GTK3），**目标架构 arm64** |

## 平台矩阵

| 端 | 构建 | 备注 |
|---|---|---|
| Windows | `flutter build windows` | MSIX 签名 |
| Android | `flutter build apk --release` | 需 `network_security_config` 允许内网 HTTP |
| iOS | `flutter build ipa` | 需 HTTPS 或 ATS 例外说明 |
| 麒麟 arm64 | `flutter build linux --target-platform linux-arm64` | 需在 arm64 机器上构建或交叉编译 |
