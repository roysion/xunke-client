# 麒麟客户端（arm64）

目标：**银河麒麟 V10 SP1 / 飞腾 arm64（或海光 x86_64）**。

Flutter Linux desktop 走 GTK3，arm64 引擎自 3.22+ 提供，可直接构建。
若目标机为**龙芯 LoongArch**，Flutter 无引擎，需退回 Qt6/QML 单独实现——**待确认设备型号**。

## 打包目标

- `.deb`（首选，麒麟自带 apt/dpkg）
- `AppImage`（免安装分发）

## 运行依赖

`libgtk-3-0`、`libblkid1`、`liblzma5`、`libmpv2`（media_kit 需 libmpv）
