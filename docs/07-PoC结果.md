# M0 PoC 验证结果

> 执行时间：2026-12-08 23:29–23:31
> 账号：15126790321（向怀贵，西畴县数字资源平台 / 区管理员）
> 结论：**登录链路全通；播放与录制链路全通；区域巡课接口被权限拦截（待解决）**

## 1. 结论表

| 假设 | 结果 | 证据 |
|---|---|---|
| H1 能登录并拿到 token | ✅ 通过 | 三步登录成功，拿到 JWT（1055 字符） |
| H1b 能取到流地址 | ✅ 通过 | 点播 `itemPlayWithSignalNames` 返回带签名的 HLS |
| H2 能拉流并落盘 | ✅ **通过** | ffmpeg `-c copy` 30 秒 → 5.0MB MP4，h264 960×540 + aac 48k |
| H2b 能抽音频喂 ASR | ✅ 通过 | 16kHz 单声道 WAV，30s / 939KB |
| H3 转写 + 量表分析 | ⏸ 未执行 | 缺 ASR 与模型 API Key |
| 区域巡课列表 | ❌ 401 | `pageForRegionTour` 系列全部「当前账号权限不足」 |

## 2. 登录链路（重要修正）

原以为三步各要一次验证码，实测**只要解一次**，且同一 `captchaKey` 可反复试错：

```
GET  edu-user/avaWsCaptcha?captchaKey=<毫秒时间戳>     → 108×40 四位图片
GET  edu-user/my/user/itemKeyForLoginSimpleV2           → RSA 公钥（验证码校验点）
POST edu-user/my/user/loginSimpleV2          (form)     → { ticket, userRelationList }
POST edu-user/my/user/loginSimpleV2ForTicket (form)     → { token, ... }
```

**实测细节：**

- 在同一个 `captchaKey` 上先用错误码 `ZZZZ` 请求，返回「验证码错误」；随后用正确码请求 → **成功**。
  → 说明验证码**可重试、不一次性消费**。这对客户端意义很大：用户输错可原地重试，不必刷新图片。
- 三个步骤复用同一 `captcha` + `captchaKey`，全部通过。
- 密码加密：RSAES-PKCS1-v1_5，Base64 输出（JSEncrypt 等价），密文 344 字符，服务端接受。
- 登录返回 `userRelationList`：本账号 1 个身份，`schoolId=0`（区级），角色含「区管理员/区域教研员/区域后台业务管理员」等 7 个。

**客户端可简化**：一次验证码 → 一次登录，无需在每步之间重新取码。

## 3. Token

- 形式：JWT（`eyJhbGciOiJIUzI1NiJ9...`），长度 1055。
- 传递方式：**header `token: <jwt>`**（非 `Authorization: Bearer`，后者返回「凭证失效」）。
- 过期：`expireTime: 0`（未给出具体时刻，需按 401 处理并刷新）。

## 4. 媒体链路（关键发现）

### 4.1 流地址

`edu-video/protect/video/itemPlayWithSignalNames?id=<videoId>` 返回：

```json
{
  "video_play_type": "VIRTUAL_VIDEO_PLAY",
  "streams": [{ "name": "课堂实录", "url": "http://.../vv/<videoId>/group1/M00/00/04/xxx.mp4/index.m3u8?t=1796873400&sign=..." }],
  "HLS_HD": "http://.../index.m3u8?t=...&sign=..."
}
```

- URL 带 `t`（到期时间戳）与 `sign`（HMAC 签名），有效期约 **36 小时**。
- **媒体请求不需要 token 头**：`curl` 与 `ffmpeg` 均裸请求成功。签名即鉴权。
- 结论：客户端播放前必须**先换一次地址**，不能缓存长期使用。

### 4.2 加密

m3u8 内含：

```
#EXT-X-KEY:METHOD=AES-128,URI="/edu-video/public/video/decryptKey?ticket=&id=<videoId>&t=<ts>&sign=<sig>",IV=0x...
```

- 标准 **AES-128** HLS 加密，密钥由带签名的 `decryptKey` 接口下发。
- **这是好消息**：AES-128 是 HLS 标准加密，mpv/ExoPlayer/AVPlayer 原生支持，无需移植平台那个 WASM。
- 平台前端的 `hlsMultiStreamProcess.wasm` 主要用于**多路 TS 合成与会话内解密**，我们改用原生多解码器即可绕开。

### 4.3 录制实测

```bash
ffmpeg -t 30 -i "<signed m3u8>" -c copy -movflags +faststart out.mp4
```

| 项 | 结果 |
|---|---|
| 输出 | 5.0 MB / 30s |
| 视频 | h264 960×540 |
| 音频 | aac 48000Hz 立体声 |
| 耗时 | 约 3 秒（远快于实时，因 VOD 无实时约束） |
| 是否需要转码 | **否**，`-c copy` 直通 |

→ **录制方案成立**：零转码、CPU 极低。按 5MB/30s 估算，45 分钟课堂约 **450MB**。

### 4.4 音频抽取

```bash
ffmpeg -i out.mp4 -vn -ac 1 -ar 16000 -c:a pcm_s16le audio16k.wav
```

30 秒 → 939 KB，符合云端 ASR 与 Whisper 的输入规格。

## 5. 阻塞项：区域巡课接口 401

以下接口对该账号统一返回 `{"code":"401","message":"当前账号权限不足"}`：

- `edu-live/protect/campus/pageForRegionTour`
- `edu-live/protect/building|floor/pageForRegionTour`
- `edu-live/protect/recordEquipment/pageForRegionTour`
- `edu-live/protect/live/itemForRegionTour`、`itemWithLiveMember`
- `edu-basic/protect/school/pageForRegionalLiveRoom`

但 `edu-live/protect/live/pageEffectiveLive`（直播列表）与 `edu-video/*` 正常。请求头只认 `token`，已排除头部问题。

`userRpInfo` 显示该账号有 7 组角色、共 48/44/38/36/65/20 项权限码（P2、P3、P21、P31、P63…），但**不含区域巡课所需权限**。

**推断**：区域巡课是按「区域绑定」授权的独立权限位，需平台管理员为该账号（或督学账号）开通「区域巡课 / 在线巡课」模块权限。

**影响**：没有它，客户端无法列出教室、无法进入巡课页主流程 —— 必须解决，否则项目无法验收。

## 6. 下一步

1. **（用户侧）** 用平台管理后台给测试账号开通「在线巡课/区域巡课」权限，或提供一个有该权限的督学账号。
2. **（我方）** 拿到权限后立即补测：教室列表 → `liveStream` 直播流 → 实时录制。
3. **（我方）** H3：接 ASR（或先用人工转写）跑通量表分析，验证报告质量。
4. 把本节结论回写到 `docs/01` 与 `docs/05`。

## 7. 复现脚本要点

```bash
# 1. 取验证码（记住 captchaKey）
curl "http://183.224.148.37:90/edu-user/avaWsCaptcha?captchaKey=<ms>"
# 2. 换 RSA 公钥（同时也校验了验证码）
curl "http://183.224.148.37:90/edu-user/my/user/itemKeyForLoginSimpleV2?loginNo=...&guestId=...&captcha=XXXX&captchaKey=<ms>"
# 3. 登录（form-urlencoded，password 为 RSA 密文）
# 4. 后续请求：-H "token: <jwt>"
```

> 所有实测样本（m3u8 片段、录制文件、音频）仅保存在本地 `.tools/`，**不入库**。

---

## 8. H3 分析链路：已跑通（2026-12-08 23:50）

DeepSeek Key 已实测可用（服务端实际路由到 `deepseek-flash`）。用 `prototype/score_rubric.py` + 你的六维量表，对一份 24 段样例转写做了完整评分。

### 8.1 结果

| 维度 | 权重 | 得分 | 置信度 | 证据条数 |
|---|---:|---:|---:|---:|
| 学习目标 | 15 | 82 | 0.72 | 8 |
| 学习内容 | 30 | 72 | 0.78 | 8 |
| 教学策略 | 20 | 88 | 0.85 | 6 |
| 思维品质 | 20 | 82 | 0.80 | 7 |
| 数字素养 | 5 | 45 | 0.70 | 5 |
| 课堂文化 | 10 | 88 | 0.82 | 8 |
| **总分** | 100 | **79.0（合格）** | 覆盖率 100% | — |

报告见 `prototype/out/report.md`。每条结论都带原文证据与时间戳，可直接跳转核验。

### 8.2 三个实测教训（已回写规范）

1. **LLM 的时间戳是编的。** 模型把 577s 的片段标成 1s。必须按 `quote` 原文反查真实片段，未命中的证据直接丢弃。已写入 `docs/05` §4.4。
2. **覆盖率不足时不能除以 100。** 同一节课在 45% 覆盖率下算出 33 分（待改进），归一化后 80 分（良好）——结论完全相反。已改为 `Σ(score×weight)/coverage`。
3. **检索不能太窄。** 首版按关键词只召回 2-4 段，导致"学习内容""教学策略"被判"证据不足"（假阴性）。短转写应全量投喂，长转写才检索。

### 8.3 一致性观察

同一输入跑了两次：总分 80.0 / 78.95，单维度最大摆动 6 分（学习内容 78→72）。

→ 印证了 `docs/03` 的判断：**必须先做校准**（30-50 节人工盲评），否则 ±6 分的抖动足以让"合格/良好"的界线随机会晃。

### 8.4 尚未覆盖

- 真实课堂 ASR（无 ASR 服务，样例为人工转写）
- 说话人分离（样例已标注 speaker）
- 45 分钟长文本的分块策略
- 前端渲染（报告目前是 Markdown）
