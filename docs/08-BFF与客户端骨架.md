# BFF 与客户端骨架

> 对应代码：`server/bff/`（Node 20+，零依赖）、`apps/flutter/`（Flutter 3.50.2 / Dart 3.14.2）

## 1. 为什么客户端必须先连 BFF

| 问题 | 客户端直连平台 | 经 BFF |
|---|---|---|
| 平台只有 `http://IP:90` | iOS ATS / Android 9+ 直接拦截 | BFF 终结 HTTPS |
| token 30 分钟过期 | 每端各自实现续期 | 服务端统一续期 |
| 密码需 RSA 加密 | 密码进客户端，可被提取 | 密码只到 BFF |
| ASR / 模型密钥 | 存在用户设备 | 留在服务端 |
| 平台接口变更 | 四端发版 | 服务端一处适配 |

## 2. BFF 能力

```
GET  /healthz              健康检查（含 asr provider、会话数）
GET  /auth/captcha?key=    透传验证码图片，回 X-Captcha-Key
POST /auth/login           三步登录，签发 BFF 自己的 session
POST /auth/logout          注销
ALL  /api/<平台路径>        代理（自动注入 token、401 自动 refresh 重试一次）
POST /asr/transcribe       16k 单声道 WAV → 带时间戳片段
```

- 平台 token 只在服务端内存中，客户端拿到的是 `sid`（`Authorization: Bearer <sid>`）。
- token 401 / `code=-10000` 时自动 `refreshToken` 并重试一次；失败才要求重新登录。
- 自签证书首次启动自动生成（`conf/dev-*.pem`，已 gitignore）。

### 运行

```bash
cd server/bff
npm start                 # HTTPS :8443（自签证书）
BFF_HTTP_ONLY=1 npm start # HTTP  :8080，仅本地调试
npm test                  # 冒烟测试（9 项）
```

### 环境变量

| 变量 | 说明 |
|---|---|
| `PLATFORM_BASE` | 平台地址，默认 `http://183.224.148.37:90` |
| `BFF_PORT` / `BFF_PORT_HTTP` | 监听端口 |
| `BFF_SEED_TOKEN` | **仅开发**：用已有 token 预置会话 |
| `IFLYTEK_APPID` / `IFLYTEK_APIKEY` / `IFLYTEK_APISECRET` | 讯飞密钥；缺省时 ASR 降级为 mock |

## 3. 讯飞 ASR 接入

采用**语音听写（IAT）WebSocket 流式接口**：

```
签名串 = "host: iat-api.xfyun.cn\ndate: <RFC1123>\nGET /v2/iat HTTP/1.1"
sig    = base64(HMAC-SHA256(apiSecret, 签名串))
auth   = 'api_key="<key>", algorithm="hmac-sha256", headers="host date request-line", signature="<sig>"'
```

- 音频要求：16kHz / 16bit / 单声道 PCM（WAV 自动去头）。
- 每 40ms 一帧（12800 字节）推送，`dwa: wpgs` 开启动态修正。
- 无密钥时返回 `mock` 片段，保证端到端可联调。

### 实测结果（已切换到「录音文件转写大模型」）

**产品**：讯飞「录音文件转写大模型」（非实时，个人免费包）
**接口**：`https://office-api-ist-dx.iflyaisol.com/v2/upload` → `/v2/getResult`

| 项 | 结果 |
|---|---|
| 30s 音频 | 4.0s 出结果（**~7.5 倍实时**） |
| 时间戳 | **讯飞原生毫秒级**（`st.bg`/`st.ed`），非估算 |
| 分句 | 按语义句切分，直接可用作证据锚点 |
| 领域优化 | `pd=edu`（教育领域） |
| 方言 | `language=autodialect`（中英 + 202 种方言免切） |
| 上限 | 5 小时 / 500MB —— **一节 45 分钟课直接整段传** |

**关键坑（签名机制与旧接口完全不同）：**

1. 签名 = 参数按键名排序 → `key=urlencode(value)` 用 `&` 连接 → HMAC-SHA1(secret) → base64；
2. **签名只放请求头 `signature`，绝不能拼进 query** —— 拼进去就报 `signature is error`；
3. `dateTime` 必须是 `yyyy-MM-ddTHH:mm:ss+0800`（时区无冒号）；
4. **`duration` 必传**，否则 `100003 duration is empty`（可用 `durationCheckDisable=true` 关闭校验）。

**旧版 IAT 的问题（已弃用为降级方案）：**
时间戳要靠"已送音频位置"推算，发送快于实时就会塌缩；且 `sn` 不能当句序。

### 早期实测结果（2026-12-09 01:25，真实课堂音频）

| 项 | 结果 |
|---|---|
| 签名与鉴权 | ✅ 通过 |
| 识别速度 | 60s 音频约 2s（**~30 倍实时**） |
| 输出 | 分句文本 + 时间戳（窗口内按字数比例分配） |
| 术语识别 | ✅ 教育/心理领域词准确（"自杀家族史""高危时期""课件"） |

**踩过的坑：**

1. **录音文件转写（LFASR）接口未开通** —— 返回 `26601 非法应用信息|no appId info`。该 AppID 只开了「语音听写（IAT）」，走不了长音频转写。
2. **IAT 返回的 `sn` 不能用作句序** —— 按 sn 覆盖会只剩最后一分片（实测只剩一个"。"）。
3. **发送快于实时会让时间戳塌缩** —— 一次送完整段时，所有文本被压到末尾几秒。
   → 改为 **60s 分窗**：窗口内误差 ≤ 60s，且可并发，45 分钟课堂约 3–5 分钟出结果。

**精度说明**：窗口内时间按字数比例分配，属估算而非 ASR 原生时间戳。
对"证据锚点"够用（因为还会按 quote 回锚到真实片段），但不能再当作精确时间轴。

## 4. Flutter 四端骨架

```
apps/flutter/lib/
├── main.dart            应用入口 + 主题
├── app_state.dart       BFF 地址（--dart-define=BFF_BASE）+ 全局客户端
├── api_client.dart      验证码 / 登录 / 教室列表 / 取流
└── pages/
    ├── login_page.dart  账号密码 + 原生验证码弹层
    ├── rooms_page.dart  教室网格（按学校切换、刷新、直播状态角标）
    └── room_page.dart   取流 + 播放占位 + 录制占位 + AI 报告入口
```

已生成四端工程目录：`android/`、`ios/`、`linux/`、`windows/`。

### 构建

```bash
cd apps/flutter
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build windows        # Windows
flutter build apk --release  # Android
flutter build ipa            # iOS（需 macOS）
flutter build linux --target-platform linux-arm64   # 麒麟 arm64
```

> 麒麟 arm64：Flutter Linux desktop（GTK3）需在 arm64 机器或交叉环境中构建；
> 依赖 `libgtk-3-0`、`libmpv2`（media_kit）。

### 已验证

| 项 | 结果 |
|---|---|
| `flutter analyze` | 仅 4 条 info（`material.dart` 在 3.50 起标记弃用，指向 `material_ui`），无 error |
| `flutter test` | 1 个 widget 测试通过 |
| `flutter pub get` | 4 个包解析成功（走 `pub.flutter-io.cn` 镜像） |
| 四端目录 | windows/android/ios/linux 均已生成 |

### 未验证

- `flutter build linux`：本机缺 GTK/clang/ninja 工具链，未编译。
- 真机运行未验证（本机无 Android SDK / GTK 工具链）。
- 录制（ffmpeg）尚未接入。

## 4.1 播放器（media_kit / libmpv）

已接入 `media_kit` + `media_kit_video` + `media_kit_libs_video`：

- `lib/widgets/player_view.dart`：`Player` + `VideoController` 封装，切换 URL 自动重开；
- `room_page.dart`：取到流后**自动播放第一路**，优先 HLS（AES-128 原生支持），其次 FLV；
- 后续录制将复用同一个 `Player` 实例的连接，避免二次拉流。

> Linux/麒麟运行需系统装 `libmpv2`；Windows/Android/iOS 由 `media_kit_libs_video` 自带。

## 4.2 分析端点（/analysis/score）

```
POST /analysis/score
{ "transcript": {"meta":{"durationMs":…},"segments":[…]}, "model":"deepseek-chat" }
# 或演示：{ "sample": true }  ← 用 prototype/sample_transcript.json
```

分工：

| 环节 | 归属 |
|---|---|
| 量表解析、提示词构造、硬指标、证据回锚、加权/覆盖率 | **Rust**（`xunke-score` CLI） |
| 模型调用、并发（3）、单维失败降级 | Node（BFF） |

响应含：六维分数、置信度、**证据锚点（真实时间戳）**、建议、总分/覆盖率/等级、token 与耗时。

**无有效证据时不给分**：回锚失败的证据全部丢弃，若某维度一条都不剩，`score` 强制为 null——这是刻意的，宁可报告"证据不足"也不给假分。

### 运行时依赖

BFF 通过子进程调用 `xunke-score`：

```bash
SCORE_BIN=/path/to/xunke-score npm start
```

二进制由 CI 构建并作为 artifact 发布（`xunke-score-linux-x64`），本地开发可下载：

```bash
gh run download -n xunke-score-linux-x64 -D .tools/bin -R roysion/xunke-client
chmod +x .tools/bin/xunke-score
```

### 4.3 实测（2026-12-09 01:35）

```
POST /analysis/score {"sample": true}   →  HTTP 200 in 6.1s
```

| 指标 | 结果 |
|---|---|
| 总分 | 74.2（合格），覆盖率 95% |
| 耗时 | 6.1 秒（6 维度并发 3） |
| Token | 8,090 |
| **证据回锚命中率** | **全部 6 个维度 100%** |

分维度：学习目标 78 / 学习内容 62 / 教学策略 82 / 思维品质 78 / 课堂文化 82 / 数字素养 **null**（模型判无有效证据，被引擎剔除，故覆盖率 95%）。

这正是设计要的行为：**没有证据的维度不给分，而不是给个 70 分凑数**。

## 5. BFF 端到端实测（2026-12-09 01:10）

用真实账号走完 BFF 全链路：

```
GET  /auth/captcha               → 108×40 JPEG，回 X-Captcha-Key
POST /auth/login {captcha}       → {"session":"8da4eeff…","user":{…向怀贵…}}
GET  /api/edu-live/public/recordEquipment/page?schoolId=…  → 3 间教室
GET  /api/edu-user/my/user/item  → 用户资料
```

教室数据（经 BFF 代理返回）：

```
西畴县兴街镇第二小学实验室201（二年级1班）
西畴县兴街镇第二小学实验室202（二年级2班）hdmi口坏
西畴县兴街镇第二小学教学楼104（四年级4班）
```

**新发现：验证码在同一 key 上可反复试错，但登录成功后即失效。**
（同一 key 连续 4 次错误仍可重试；成功后再次使用返回「验证码错误」）

→ 客户端设计：输错原地重试；登录成功后必须刷新验证码，不能复用。

## 6. 下一步

1. 接入 `media_kit` 播放 HLS（含 AES-128）。
2. 录制：复用播放连接 + ffmpeg `-c copy`，落地 `xunke-recorder`。
3. 把 `prototype/score_rubric.py` 的评分协议移植到 `core/crates/analysis`。
4. 用真实讯飞密钥打通 ASR，拿真实课堂音频测字错率。
