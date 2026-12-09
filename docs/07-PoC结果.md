# M0 PoC 验证结果

> 执行时间：2026-12-08 23:29–23:31
> 账号：151****0321（向怀贵，西畴县数字资源平台 / 区管理员）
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

## 5. 巡课接口：结论更正（重要）

### 5.1 原先的误判

初测时 `/protect/` 系列全部 401「当前账号权限不足」，据此判断"账号缺区域巡课权限"。
**这个判断是错的。** 同一批能力的 `/public/` 版本可用，账号没有问题。

### 5.2 实际可用的接口

| 能力 | 接口 | 状态 |
|---|---|---|
| 教室列表 | `edu-live/public/recordEquipment/page?schoolId=` | ✅ 返回真实教室 |
| 校区 | `edu-live/public/campus/page?schoolId=` | ✅（该校区无记录，空数组） |
| 楼栋/楼层 | `edu-live/public/building|floor/page` | ✅ 但需 campusId/buildingId |
| 取直播流 | `edu-live/public/live/liveStream?id=&schoolId=` | ✅ 权限通过，夜间无直播故返回「直播不存在」 |
| 直播列表 | `edu-live/protect/live/pageEffectiveLive` | ✅ |
| 点播播放地址 | `edu-video/protect/video/itemPlayWithSignalNames?id=` | ✅ |
| **区域巡课（区域级视图）** | `edu-live/protect/*/pageForRegionTour` | ❌ 401（需区域授权） |

实测教室数据（西畴县兴街镇第二小学）：

```
西畴县兴街镇第二小学实验室201（二年级1班）
西畴县兴街镇第二小学实验室202（二年级2班）hdmi口坏
西畴县兴街镇第二小学教学楼104（四年级4班）
```

字段含 `id`（教室/设备 id）、`name`、`currentLiveId`（当前直播 id，夜间为 null）。

### 5.3 对项目的影响

- **核心巡课流程可以完全基于 public 接口实现**，不依赖区域授权。
- `/protect/` 的 `pageForRegionTour` 只影响"区县级全景视图"，属于增强功能，可后置。
- **直播流只能在课堂时段验证**（夜间 `currentLiveId` 为空）。这不影响开发，但 PoC 的"实时录制"一项必须等有课的时段复测。

### 5.4 客户端取流链路（已确认）

```
① 选学校   edu-live/public/recordEquipment/page?schoolId=<sid>
② 取教室   → 得到 equipment.id / currentLiveId
③ 取流地址 edu-live/public/live/liveStream?id=<currentLiveId>&schoolId=<sid>
④ 播放     签名 HLS（AES-128），无需 token 头
⑤ 录制     ffmpeg -c copy（已验证）
```

### 5.5 Token 生命周期

- JWT `exp` 实测约 **30 分钟**，`rp` 字段是位图权限集，`refreshToken` 可用于续期。
- 客户端需实现：401 → 用 refreshToken 换新 token → 重试一次；失败再走登录。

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

---

## 9. 直播流实测（2026-12-09 08:20–08:30）

### 9.0 更正：classroom 页面的正确取流接口

实测 patrol 应用的教室页（`#/classroom/<教室id>`）用的是：

```
GET edu-live/protect/recordEquipment/stream
    ?recordEquipmentId=<教室id>&schoolId=0
→ [{streamNo:12,hls:…},{streamNo:13,…},{streamNo:20,…}]
```

要点：

- 参数是 `recordEquipmentId`，传 `id=` 会报「recordEquipmentId 参数不存在」；
- **`schoolId` 必须传 `0`**：区域账号传具体学校 id 会被判「当前账号权限不足」；
- 设备未开播时返回 `70004 设备不是直播状态`，可据此判断。

`edu-live/public/live/liveStream`（按 liveId 取流）仍然可用，但只适用于「已排课并开播」的直播，
教室页视角应当用 `recordEquipment/stream`。

### 9.1 如何找到"正在直播"的教室（已废弃，保留备查）

`edu-live/public/recordEquipment/page` 只返回 `id/name/ifOnLive`，**不含 currentLiveId**；
`liveStream` 传设备 id 会报「直播不存在」。正确路径是查当天直播列表：

```
GET edu-live/public/live/listForMonth
    ?startTimeGe=2026-12-09 00:00:00&startTimeLe=2026-12-09 23:59:59
    &endTimeGe=2026-12-09 00:00:00&endTimeLe=2026-12-09 23:59:59
→ data[0].dateList[]  每项含 liveState(1=进行中)、id、schoolId、presenterRecordEquipmentName
```

再用 `id=liveId&schoolId=` 调 `liveStream`。

### 9.2 三路信号

实测一间正在上课的教室返回 **3 路**，均为 h264 1920×1080：

| streamNo | 后缀 | 含义 | 实测 |
|---|---|---|---|
| 12 | `_TP` | 教师/教室全景（后视角，含黑板与学生） | ✅ 正常 |
| 13 | `_SP` | 学生区（前视角，可见教师背影） | ✅ 正常 |
| 20 | `_PC` | 教师电脑画面 | 视 HDMI 接入而定 |

流地址形如：

```
http://183.224.148.37:90/media-server/hls/ava_<设备id>_TP/hls.m3u8?&timeout=<ts>&ticket=<md5>
```

- `timeout` 是到期时间戳，`ticket` 是流级票据，**每次取流都要重新申请**；
- 与点播一样，**媒体请求不需要 token 头**。

### 9.3 录制实测

```
ffmpeg -t 240 -i <TP m3u8> -c copy lesson.mp4   → 240s / 84MB
```

15 秒片段：TP 6.0MB、SP 8.5MB、PC 0.64MB（黑屏时极小）。

### 9.3.1 全区扫描结果（2026-12-09 08:35）

对全区 42 所学校、所有 `ifOnLive=true` 的教室逐个取流并抽帧测亮度（YAVG）：

| 指标 | 数量 |
|---|---|
| 正在直播的教室 | **31** |
| 三路信号齐全且画面正常 | **14** |
| 电脑画面纯黑（YAVG=16） | 7 |
| 电脑信号缺失（无 20 路） | 3 |
| 取流失败 | 7 |

**黑屏检测可用 `ffmpeg signalstats` 的 YAVG 判定**（阈值 20 左右），这是客户端必须做的兜底：
否则督学会把"HDMI 没接"误判成"老师没放课件"。教室名里直接写 `hdmi口坏` 的就有 2 间。

### 9.4 一个真实问题：PC 画面可能是黑的

兴街二小「教学楼204（三年级4班）**前HDMI口坏**」这间教室，TP/SP 正常，PC 全黑。
→ 客户端必须**检测黑屏/静止画面**并提示"该教室电脑画面未接入"，否则督学会误以为没开课件。

### 9.5 ASR 在真实课堂的表现（重要）

对 240 秒真实课堂音频（三年级英语，学生分组朗读）做转写：

| 项 | 结果 |
|---|---|
| 整段一次提交 | 仅返回前 20 秒（4 句），其余被判为无语音 |
| 60s 分块 | 5 块中 3 块成功、2 块失败（`failType: 6`） |
| 有效转写占比 | 约 42s / 240s ≈ **18%** |

**原因**：该课堂大部分时间学生在**齐读**，多人同时说话形成 babble，ASR 直接判失败。

对策（已实现分块容错）：
- 按 60–120s 分块提交，**失败块跳过而不是整段失败**；
- 结果中返回 `okChunks/failedChunks`，报告必须显示"有效语音覆盖率"；
- 教师独白段（指令、讲授）识别良好，齐读段基本不可用 —— 这对"以教师讲授为主"的课影响小，对"小组活动课"影响大。
