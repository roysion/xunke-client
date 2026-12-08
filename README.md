# 在线巡课客户端（Windows / Android / iOS / 麒麟 arm64）

面向**在线巡课**场景的四端原生客户端：登录 → 选教室 → 多画面巡课 → 本地录制 → 语音转写 → **量表驱动的 AI 分析**。

不嵌入平台网页；UI 由 Flutter 绘制，业务核心为 Rust。

## 状态

**阶段：M0 PoC 准备中**（骨架已建，未开始联调）

- 已完成：平台逆向分析、接口清单、量表结构化、仓库骨架
- 待完成：真实登录抓流、录制落盘验证、ASR+LLM 闭环验证

## 文档

| 文档 | 内容 |
|---|---|
| [可行性评估报告](docs/01-可行性评估报告.md) | 平台技术栈、可行性判定、技术选型、工作量与风险 |
| [接口清单](docs/02-接口清单.md) | 430 个平台接口（**内部资料，勿公开**） |
| [功能扩展建议](docs/03-功能扩展建议.md) | 差异化功能、教学法硬指标、成本优化、优先级 |
| [范围定稿](docs/04-范围定稿.md) | PRD：做什么、不做什么、里程碑、验收 |
| [量表规范](docs/05-量表规范.md) | 量表 JSON 结构、六维证据映射、评分协议 |
| [量表样例](docs/rubric/liuwei-v1.json) | 《"六维"品质课堂教学评价量表》结构化结果 |
| [M0 PoC 结果](docs/07-PoC结果.md) | 实测：登录全通、HLS 拉流录制成功、取流链路确认 |
| [BFF 与客户端骨架](docs/08-BFF与客户端骨架.md) | BFF 接口、讯飞 ASR 接入、Flutter 四端骨架 |

## 架构

```
apps/flutter      四端 UI（Flutter）
core/crates       Rust 核心
  ├─ api          平台接口类型与端点（无 IO）
  ├─ auth         设备指纹 / 口令加密抽象 / 登录表单
  ├─ rubric       量表引擎（校验 / 加权 / 覆盖率）
  ├─ recorder     ffmpeg 参数与录制状态机
  ├─ analysis     转写→硬指标→证据→评分 管线
  └─ ffi          C ABI（供 Flutter 调用）
server/bff        反代 / 转码 / ASR / 模型路由（未实现）
docs              设计与分析文档
```

### 三条硬约束（来自平台逆向结论）

1. **平台只有 HTTP:90，无 HTTPS** → iOS ATS / Android 9+ 会拦截，必须走 BFF 或推动平台升级。
2. **禁止录屏**：录制复用播放连接 + `ffmpeg -c copy`，零转码。
3. **禁止无证据的 AI 评分**：每个分数必须锚定到时间戳与原文，证据不足时输出 `null` 而非默认分。

## 本地开发

```bash
# Rust 核心
cd core && cargo test --all

# BFF（HTTPS 终结 + 平台代理 + ASR）
cd server/bff && npm start && npm test

# Flutter 客户端（四端工程已生成）
cd apps/flutter && flutter pub get && flutter test
flutter run -d windows --dart-define=BFF_BASE=https://127.0.0.1:8443
```

## 安全约定

- 本仓库为 **private**：含第三方平台接口逆向资料，公开可能构成侵权。
- API Key、抓包、账号口令一律不入库。
- `evidence/raw/`（平台前端产物与安装包）已被 `.gitignore` 排除。

## 授权状态

本项目为**使用方自行开发的非官方客户端**，尚未取得平台厂商授权：

- 不对公开商店分发，不作为商品销售；
- 面向学校的正式使用需先取得书面授权与教育 App 备案。

详见 [可行性评估报告 §14.4](docs/01-可行性评估报告.md)。
