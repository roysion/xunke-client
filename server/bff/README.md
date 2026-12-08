# BFF（Backend for Frontend）

**未实现，仅设计。** 作用见 `docs/06-架构设计.md`。

## 为什么必须有

1. 平台只有 `http://IP:90`，**无 HTTPS**——iOS ATS / Android 9+ 会拦截；BFF 终结 TLS。
2. 模型 API Key 不能落在客户端；ASR/LLM 算力集中调度。
3. 平台接口随时可能变更，服务端一处适配，客户端免发版。

## 规划模块

| 模块 | 职责 |
|---|---|
| `gateway` | 平台接口反代、token 注入、限流、审计日志 |
| `stream` | 流地址重签、转封装、抽帧（缩略图用） |
| `asr` | 转写任务队列、结果缓存（同课复用） |
| `ai` | 模型路由（DeepSeek/通义/智谱）、配额、结果落库 |
| `store` | 录制索引、分析结果、证据审核状态 |

## 技术栈建议

Rust + axum（与 `core/` 同语言，可复用 `xunke-rubric`、`xunke-analysis`）。
