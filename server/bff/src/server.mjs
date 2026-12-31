// BFF 入口：HTTPS 终结 + 平台接口代理 + 会话 + ASR。
//
// 为什么需要它（见 docs/06）：
//   平台只有 http://IP:90，iOS ATS / Android 9+ 会拦截明文；模型与 ASR 密钥不能下发到客户端。
//
// 运行：
//   npm start                # HTTPS :8443（自签证书自动生成）
//   BFF_HTTP_ONLY=1 npm start # HTTP  :8080（仅本地调试）

import http from "node:http";
import https from "node:https";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

import { PlatformClient } from "./platform.mjs";
import { transcribeFileChunked, mockTranscribe, asrConfigFromEnv } from "./iflytek.mjs";
import { scoreLesson, engineAvailable } from "./analysis.mjs";
import { roomQuality, roomQualityBatch, clearQualityCache, roomSignals } from "./quality.mjs";
import { homeSummary, clearSummaryCache } from "./summary.mjs";
import { openRoom } from "./rooms.mjs";
import { startRecord, stopRecord, listRecords, liveState, markRecord, cleanupRecords, recordDetail, loadPersistedRecords, deleteRecord, recordStorage } from "./record.mjs";
import { chatAboutLesson } from "./chat.mjs";
import { latestRelease, assetFor } from "./update.mjs";
import { localPackageInfo, packagePath, latestLocalVersion } from "./packages.mjs";
import { Readable } from "node:stream";
import { compositeFilter } from "./ffmpeg_lib.mjs";
import { spawn } from "node:child_process";
import { readXlsx, rubricFromRows } from "./xlsx.mjs";
import { schoolRoomHealth, clearHealthCache } from "./health.mjs";
import { schoolOverview, schoolsStats } from "./overview.mjs";
import { probeRoom } from "./probe.mjs";
import { ssoStart, ssoSendSms, ssoSmsLogin } from "./sso.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const CONF = path.join(HERE, "..", "conf");

const PORT_HTTPS = Number(process.env.BFF_PORT ?? 8443);
const PORT_HTTP = Number(process.env.BFF_PORT_HTTP ?? 8080);
const PLATFORM_BASE = process.env.PLATFORM_BASE ?? "http://183.224.148.37:90";
const HTTP_ONLY = process.env.BFF_HTTP_ONLY === "1";
const MAX_BODY = 64 * 1024 * 1024;

const ACCESS_TOKEN = process.env.BFF_ACCESS_TOKEN || "";

const sessions = new Map(); // sid -> { client, createdAt }
const smsCooldown = new Map(); // mobile -> 最近发送时间
const SESSION_MAX_AGE_MS = Number(process.env.BFF_SESSION_HOURS || 8) * 3600_000;
const SERVER_VERSION = "0.67.0";
const recentErrors = []; // 最近错误（状态页用）
process.on("unhandledRejection", (e) => noteError(`unhandledRejection: ${e}`));
process.on("uncaughtException", (e) => noteError(`uncaught: ${e?.message || e}`));

function noteError(msg) {
  recentErrors.push({ at: new Date().toISOString(), msg: String(msg).slice(0, 200) });
  if (recentErrors.length > 50) recentErrors.shift();
}
const asr = asrConfigFromEnv();

function log(...args) {
  console.log(new Date().toISOString(), ...args);
}

// ---------- 自签证书 ----------

function ensureCert() {
  const keyPath = path.join(CONF, "dev-key.pem");
  const crtPath = path.join(CONF, "dev-cert.pem");
  if (fs.existsSync(keyPath) && fs.existsSync(crtPath)) return { key: fs.readFileSync(keyPath), cert: fs.readFileSync(crtPath) };

  fs.mkdirSync(CONF, { recursive: true });
  const cn = process.env.BFF_CERT_CN || "xunke-bff.local";
  const extra = (process.env.BFF_CERT_SAN || "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  const san = ["DNS:localhost", `DNS:${cn}`, "IP:127.0.0.1", ...extra].join(",");
  log(`生成自签证书（SAN=${san}）`);
  execFileSync("openssl", [
    "req", "-x509", "-newkey", "rsa:2048", "-nodes",
    "-keyout", keyPath, "-out", crtPath,
    "-days", "825", "-subj", `/CN=${cn}`,
    "-addext", `subjectAltName=${san}`,
  ], { stdio: "ignore" });
  return { key: fs.readFileSync(keyPath), cert: fs.readFileSync(crtPath) };
}

// ---------- 工具 ----------

function readBody(req, limit = MAX_BODY) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (c) => {
      size += c.length;
      if (size > limit) return reject(new Error("请求体过大"));
      chunks.push(c);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

function sendJson(res, code, obj) {
  const body = Buffer.from(JSON.stringify(obj));
  res.writeHead(code, { "Content-Type": "application/json; charset=utf-8", "Content-Length": body.length });
  res.end(body);
}

/** 校验会话；失败时已写入 401 响应。开发期可用 BFF_ALLOW_ANONYMOUS=1 关闭。 */
// 登录限流：暴露公网后防止被刷验证码/撞库
const loginAttempts = new Map(); // ip -> { count, resetAt }
const LOGIN_WINDOW_MS = 5 * 60_000;
const LOGIN_MAX = 20;

function loginRateLimit(req) {
  const ip = (req.socket && req.socket.remoteAddress) || "unknown";
  const now = Date.now();
  const rec = loginAttempts.get(ip);
  if (!rec || now > rec.resetAt) {
    loginAttempts.set(ip, { count: 1, resetAt: now + LOGIN_WINDOW_MS });
    return true;
  }
  rec.count += 1;
  return rec.count <= LOGIN_MAX;
}

function touchSession(req) {
  const sid = sidFrom(req);
  const s = sid ? sessions.get(sid) : null;
  if (s) s.lastUsed = Date.now();
}

function requireSession(req, res) {
  if (process.env.BFF_ALLOW_ANONYMOUS === "1") return true;
  const sid = sidFrom(req);
  const s = sid ? sessions.get(sid) : null;
  if (s) {
    s.lastUsed = Date.now();
    return true;
  }
  sendJson(res, 401, { error: "会话无效或已过期" });
  return false;
}

function sidFrom(req) {
  const auth = req.headers.authorization || "";
  const m = /^Bearer\s+(.+)$/i.exec(auth);
  return m ? m[1] : null;
}

// ---------- 路由 ----------

async function handle(req, res) {
  const url = new URL(req.url, "http://localhost");
  const p = url.pathname;

  if (p === "/healthz") {
    return sendJson(res, 200, {
      ok: true,
      tls: !HTTP_ONLY,
      platform: PLATFORM_BASE,
      asr: asr.provider,
      sessions: sessions.size,
      seeded: sessions.has("dev-session"),
      uptime_s: Math.round(process.uptime()),
    });
  }

  // 访问口令：除健康检查外一律校验（口令内置在客户端，挡住公网扫描与陌生调用）
  if (ACCESS_TOKEN && req.headers["x-access-token"] !== ACCESS_TOKEN) {
    return sendJson(res, 401, { error: "访问口令无效" });
  }

  // 平台令牌已无法续期（refresh 失败）→ 直接让会话失效，客户端会自动回登录页
  {
    const sid = sidFrom(req);
    const s = sid ? sessions.get(sid) : null;
    if (s && s.client.tokenInvalid) {
      sessions.delete(sid);
      return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
    }
  }

  // 取验证码（透传图片 + 返回 captchaKey，客户端决定何时刷新）
  if (p === "/auth/captcha" && req.method === "GET") {
    const captchaKey = url.searchParams.get("key") || String(Date.now());
    const client = new PlatformClient({ baseUrl: PLATFORM_BASE, guestId: url.searchParams.get("guestId") || crypto.randomUUID().replace(/-/g, "") });
    try {
      const img = await client.fetchCaptcha(captchaKey);
      res.writeHead(200, { "Content-Type": "image/jpeg", "Content-Length": img.length, "X-Captcha-Key": captchaKey });
      return res.end(img);
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  if (p === "/auth/login" && req.method === "POST") {
    if (!loginRateLimit(req)) {
      return sendJson(res, 429, { error: "登录尝试过于频繁，请 5 分钟后再试" });
    }
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    const { loginNo, password, captcha, captchaKey, guestId } = body;
    if (!loginNo || !password || !captcha || !captchaKey) {
      return sendJson(res, 400, { error: "缺少 loginNo/password/captcha/captchaKey" });
    }
    const client = new PlatformClient({
      baseUrl: PLATFORM_BASE,
      guestId: guestId || crypto.randomUUID().replace(/-/g, ""),
    });
    try {
      const user = await client.login({ loginNo, password, captcha, captchaKey });
      const sid = crypto.randomBytes(24).toString("hex");
      sessions.set(sid, { client, createdAt: Date.now(), guestId: client.guestId });
      log(`登录成功 user=${user.name} sid=${sid.slice(0, 8)}…`);
      return sendJson(res, 200, { session: sid, user: { id: user.id, name: user.name, relations: user.relations } });
    } catch (e) {
      return sendJson(res, 401, { error: String(e.message || e) });
    }
  }

  // 州教育云 SSO 登录入口：返回平台 SSO 起始地址（由 App 内 WebView 打开）
  if (p === "/auth/sso/url" && req.method === "GET") {
    return sendJson(res, 200, { url: `${PLATFORM_BASE}/edu-sso/ava/login` });
  }

  // ---- 州教育云：App 原生短信登录（不再用 WebView，州平台页面会白屏）----

  // 获取短信验证码
  if (p === "/auth/sso/sms/send" && req.method === "POST") {
    if (!loginRateLimit(req)) {
      return sendJson(res, 429, { error: "操作过于频繁，请稍后再试" });
    }
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    const mobile = String(body.mobile || "").trim();
    try {
      if (smsCooldown.has(mobile) && Date.now() - smsCooldown.get(mobile) < 60_000) {
        return sendJson(res, 429, { error: "验证码已发送，请 60 秒后再试" });
      }
      await ssoSendSms(mobile);
      smsCooldown.set(mobile, Date.now());
      return sendJson(res, 200, { ok: true });
    } catch (e) {
      return sendJson(res, 400, { error: String(e.message || e) });
    }
  }

  // 手机号 + 验证码登录（州教育云 → 平台 SSO → BFF 会话）
  if (p === "/auth/sso/sms/login" && req.method === "POST") {
    if (!loginRateLimit(req)) {
      return sendJson(res, 429, { error: "登录尝试过于频繁，请稍后再试" });
    }
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    const mobile = String(body.mobile || "").trim();
    const code = String(body.code || "").trim();
    try {
      const { jwt } = await ssoSmsLogin({ platformBase: PLATFORM_BASE, mobile, code });
      const client = new PlatformClient({
        baseUrl: PLATFORM_BASE,
        guestId: crypto.randomUUID().replace(/-/g, ""),
      });
      const user = await client.adoptToken(jwt);
      const sid = crypto.randomBytes(24).toString("hex");
      sessions.set(sid, { client, createdAt: Date.now(), guestId: client.guestId });
      log(`州教育云短信登录成功 user=${user.name} sid=${sid.slice(0, 8)}…`);
      return sendJson(res, 200, { session: sid, user });
    } catch (e) {
      return sendJson(res, 401, { error: String(e.message || e) });
    }
  }

  // SSO 回调完成后，App 把拿到的平台 token 交给 BFF 建会话
  if (p === "/auth/sso/session" && req.method === "POST") {
    if (!loginRateLimit(req)) {
      return sendJson(res, 429, { error: "登录尝试过于频繁，请稍后再试" });
    }
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    const token = String(body.token || "");
    if (!token || token.split(".").length !== 3) {
      return sendJson(res, 400, { error: "缺少有效的平台 token" });
    }
    const client = new PlatformClient({
      baseUrl: PLATFORM_BASE,
      guestId: body.guestId || crypto.randomUUID().replace(/-/g, ""),
    });
    try {
      const user = await client.adoptToken(token);
      const sid = crypto.randomBytes(24).toString("hex");
      sessions.set(sid, { client, createdAt: Date.now(), guestId: client.guestId });
      log(`SSO 登录成功 user=${user.name} sid=${sid.slice(0, 8)}…`);
      return sendJson(res, 200, { session: sid, user });
    } catch (e) {
      return sendJson(res, 401, { error: String(e.message || e) });
    }
  }

  if (p === "/auth/logout" && req.method === "POST") {
    const sid = sidFrom(req);
    if (sid) sessions.delete(sid);
    return sendJson(res, 200, { ok: true });
  }

  // ASR：接收 16k 单声道 WAV/PCM，返回带时间戳的片段
  if (p === "/asr/transcribe" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const buf = await readBody(req);
    if (!buf.length) return sendJson(res, 400, { error: "音频为空" });
    try {
      if (asr.provider === "mock") {
        return sendJson(res, 200, { provider: "mock", segments: mockTranscribe(), note: "未配置 IFLYTEK_* 环境变量，返回示例文本" });
      }
      const fileName = url.searchParams.get("fileName") || "lesson.wav";
      // 允许客户端自带讯飞密钥（设置页配置），优先于服务端环境变量
      const hAppId = req.headers["x-iflytek-appid"];
      const hKey = req.headers["x-iflytek-apikey"];
      const hSecret = req.headers["x-iflytek-apisecret"];
      const creds = (hAppId && hKey && hSecret)
        ? { appId: String(hAppId), apiKey: String(hKey), apiSecret: String(hSecret) }
        : { appId: asr.appId, apiKey: asr.apiKey, apiSecret: asr.apiSecret };
      const chunkSec = Number(url.searchParams.get("chunkSec") || 120);
      const out = await transcribeFileChunked({
        buffer: buf,
        fileName,
        chunkSec,
        appId: creds.appId,
        apiKey: creds.apiKey,
        apiSecret: creds.apiSecret,
      });
      log(`转写完成 ${out.segments.length} 句（${out.okChunks}/${out.chunks} 块成功）`);
      return sendJson(res, 200, { provider: "xfyun-file", ...out });
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 评分引擎健康检查
  if (p === "/analysis/health" && req.method === "GET") {
    const ok = await engineAvailable();
    return sendJson(res, 200, {
      engine: ok,
      asr: asr.provider,
      model: process.env.DEEPSEEK_MODEL || "deepseek-chat",
      deepseekKey: Boolean(process.env.DEEPSEEK_KEY),
    });
  }

  // 课堂分析：转写 → 六维评分报告
  if (p === "/analysis/score" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    let transcript = body.transcript;
    if (!transcript && body.sample) {
      // 演示样例：无需录音即可跑通"转写→评分→报告"
      const samplePath = path.resolve(process.cwd(), "../../prototype/sample_transcript.json");
      transcript = JSON.parse(fs.readFileSync(samplePath, "utf8"));
    }
    if (!transcript || !Array.isArray(transcript.segments) || transcript.segments.length === 0) {
      return sendJson(res, 400, { error: "缺少 transcript.segments（或传 sample:true）" });
    }
    const key = String(req.headers["x-deepseek-key"] || process.env.DEEPSEEK_KEY || "");
    if (!key) return sendJson(res, 503, { error: "未配置 DeepSeek Key（可在 App 设置里填写）" });
    if (!(await engineAvailable())) {
      return sendJson(res, 503, { error: "评分引擎不可用：未找到 xunke-score（构建 core/crates/score-cli）" });
    }
    try {
      const report = await scoreLesson(transcript, key, body.rubric);
      log(`分析完成 total=${report.total} coverage=${report.coverage} ${report.meta?.elapsedMs}ms tokens=${report.meta?.tokens}`);
      return sendJson(res, 200, report);
    } catch (e) {
      return sendJson(res, 500, { error: String(e.message || e) });
    }
  }

  // 录制：开始 / 停止 / 列表
  if (p === "/record/start" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    if (!body.url) return sendJson(res, 400, { error: "缺少 url" });
    try {
      const r = startRecord({
        url: body.url,
        urls: body.urls,
        name: body.name,
        maxSeconds: body.maxSeconds,
        owner: sidFrom(req),
      });
      log(`开始录制 ${r.id} → ${r.file}`);
      return sendJson(res, 200, { ok: true, ...r });
    } catch (e) {
      return sendJson(res, 500, { error: String(e.message || e) });
    }
  }
  if (p === "/record/stop" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    return sendJson(res, 200, stopRecord(body.id, sidFrom(req)));
  }
  // 录制打点
  if (p === "/record/mark" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    return sendJson(res, 200, markRecord(body.id, body.label || "事件"));
  }

  // 录制文件（支持 Range，供边下边播/拖动进度）
  if (p === "/record/file" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    const name = url.searchParams.get("name") || "";
    const safeName = path.basename(name);
    const file = path.join(process.env.RECORD_DIR || path.resolve(process.cwd(), "../../records"), safeName);
    if (!fs.existsSync(file)) return sendJson(res, 404, { error: "文件不存在" });
    const stat = fs.statSync(file);
    const range = req.headers.range;
    if (range) {
      const m = /bytes=(\d*)-(\d*)/.exec(range) || [];
      const start = m[1] ? Number(m[1]) : 0;
      const end = m[2] ? Math.min(Number(m[2]), stat.size - 1) : stat.size - 1;
      if (start >= stat.size) {
        res.writeHead(416, { "Content-Range": `bytes */${stat.size}` });
        return res.end();
      }
      res.writeHead(206, {
        "Content-Type": "video/mp4",
        "Content-Range": `bytes ${start}-${end}/${stat.size}`,
        "Accept-Ranges": "bytes",
        "Content-Length": end - start + 1,
      });
      return fs.createReadStream(file, { start, end }).pipe(res);
    }
    res.writeHead(200, {
      "Content-Type": "video/mp4",
      "Content-Length": stat.size,
      "Accept-Ranges": "bytes",
      "Content-Disposition": `inline; filename="${encodeURIComponent(safeName)}"`,
    });
    return fs.createReadStream(file).pipe(res);
  }

  // 录制截图（指定秒）
  if (p === "/record/snapshot" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    const name = path.basename(url.searchParams.get("name") || "");
    const at = Number(url.searchParams.get("at") || 0);
    const file = path.join(process.env.RECORD_DIR || path.resolve(process.cwd(), "../../records"), name);
    if (!fs.existsSync(file)) return sendJson(res, 404, { error: "文件不存在" });
    const { spawn } = await import("node:child_process");
    const ff = spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-ss", String(at), "-i", file,
      "-frames:v", "1", "-f", "image2", "-vcodec", "mjpeg", "pipe:1"], { stdio: ["ignore", "pipe", "pipe"] });
    const chunks = [];
    ff.stdout.on("data", (d) => chunks.push(d));
    ff.on("close", () => {
      if (!chunks.length) return sendJson(res, 500, { error: "截图失败" });
      res.writeHead(200, { "Content-Type": "image/jpeg", "Content-Length": Buffer.concat(chunks).length });
      res.end(Buffer.concat(chunks));
    });
    return;
  }

  // 录制合成截图：把该任务的所有画面帧拼成一张
  if (p === "/record/snapshot3" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    const id = url.searchParams.get("id") || "";
    const at = Number(url.searchParams.get("at") || 0);
    const d = recordDetail(id);
    if (!d) return sendJson(res, 404, { error: "任务不存在" });
    const dir = process.env.RECORD_DIR || path.resolve(process.cwd(), "../../records");
    const files = (d.tracks && d.tracks.length ? d.tracks.map((t) => t.file) : [path.basename(d.file || "")])
      .filter(Boolean)
      .map((f) => path.join(dir, path.basename(f)))
      .filter((f) => fs.existsSync(f));
    if (!files.length) return sendJson(res, 404, { error: "没有可用视频" });
    if (files.length === 1) {
      const ff = spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-ss", String(at), "-i", files[0],
        "-frames:v", "1", "-f", "image2", "-vcodec", "mjpeg", "pipe:1"], { stdio: ["ignore", "pipe", "pipe"] });
      const chunks = [];
      ff.stdout.on("data", (x) => chunks.push(x));
      ff.on("close", () => {
        if (!chunks.length) return sendJson(res, 500, { error: "截图失败" });
        res.writeHead(200, { "Content-Type": "image/jpeg" });
        res.end(Buffer.concat(chunks));
      });
      return;
    }
    const args = ["-hide_banner", "-loglevel", "error"];
    for (const f of files) args.push("-ss", String(at), "-i", f);
    const vf = compositeFilter(files.length);
    args.push("-filter_complex", vf.filter, "-map", `[${vf.out}]`, "-frames:v", "1",
      "-f", "image2", "-vcodec", "mjpeg", "pipe:1");
    const ff = spawn("ffmpeg", args, { stdio: ["ignore", "pipe", "pipe"] });
    const chunks = [];
    ff.stdout.on("data", (x) => chunks.push(x));
    ff.on("close", () => {
      if (!chunks.length) return sendJson(res, 500, { error: "合成截图失败" });
      res.writeHead(200, { "Content-Type": "image/jpeg" });
      res.end(Buffer.concat(chunks));
    });
    return;
  }

  // 直播合成截图：直接抓当前三路流拼一张
  if (p === "/rooms/snapshot" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const id = url.searchParams.get("id") || "";
    const schoolId = url.searchParams.get("schoolId") || "0";
    const { fetchStreams } = await import("./streams.mjs");
    const { streams } = await fetchStreams(session.client, id, schoolId);
    const urls = streams.map((x) => x.hls || x.flv).filter(Boolean).slice(0, 3);
    if (!urls.length) return sendJson(res, 404, { error: "当前无画面" });
    const args = ["-hide_banner", "-loglevel", "error"];
    for (const u of urls) args.push("-i", u);
    const vf = compositeFilter(urls.length);
    args.push("-filter_complex", vf.filter, "-map", `[${vf.out}]`, "-frames:v", "1",
      "-f", "image2", "-vcodec", "mjpeg", "pipe:1");
    const ff = spawn("ffmpeg", args, { stdio: ["ignore", "pipe", "pipe"] });
    const chunks = [];
    ff.stdout.on("data", (x) => chunks.push(x));
    ff.on("close", () => {
      if (!chunks.length) return sendJson(res, 500, { error: "截图失败（流可能已结束）" });
      res.writeHead(200, { "Content-Type": "image/jpeg" });
      res.end(Buffer.concat(chunks));
    });
    return;
  }

  // 录制裁剪（分段）
  if (p === "/record/clip" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    const name = path.basename(body.name || "");
    const start = Number(body.start || 0);
    const end = Number(body.end || 0);
    const file = path.join(process.env.RECORD_DIR || path.resolve(process.cwd(), "../../records"), name);
    if (!fs.existsSync(file)) return sendJson(res, 404, { error: "文件不存在" });
    if (!(end > start)) return sendJson(res, 400, { error: "时间段无效" });
    const outName = name.replace(/\.mp4$/, `_${Math.round(start)}-${Math.round(end)}.mp4`);
    const outFile = path.join(path.dirname(file), outName);
    const { spawn } = await import("node:child_process");
    const ff = spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-ss", String(start), "-to", String(end),
      "-i", file, "-c", "copy", "-y", outFile], { stdio: "ignore" });
    ff.on("close", (code) => {
      if (code !== 0) return sendJson(res, 500, { error: "裁剪失败" });
      return sendJson(res, 200, { ok: true, name: outName });
    });
    return;
  }

  // 报告 AI 对话
  if (p === "/chat/report" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    const key = String(req.headers["x-deepseek-key"] || process.env.DEEPSEEK_KEY || "");
    if (!key) return sendJson(res, 503, { error: "未配置 DeepSeek Key" });
    const segs = ((body.transcript || {}).segments || []);
    if (!segs.length) return sendJson(res, 400, { error: "缺少课堂转写" });
    try {
      const r = await chatAboutLesson({ segments: segs, question: body.question, key, metrics: body.metrics || {} });
      log(`AI 对话 ${r.usedSegments} 段 ${r.tokens} tokens`);
      return sendJson(res, 200, r);
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 解析上传的 Excel 量表 → 规范 JSON
  if (p === "/rubric/parse" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const buf = await readBody(req);
    if (!buf.length) return sendJson(res, 400, { error: "文件为空" });
    try {
      const wb = readXlsx(buf);
      const rubric = rubricFromRows(wb);
      return sendJson(res, 200, { ok: true, rubric });
    } catch (e) {
      return sendJson(res, 400, { error: String(e.message || e) });
    }
  }

  // 手动触发清理
  if (p === "/record/cleanup" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    return sendJson(res, 200, cleanupRecords());
  }

  if (p === "/record/delete" && req.method === "POST") {
    if (!requireSession(req, res)) return;
    const body = JSON.parse((await readBody(req)).toString("utf8") || "{}");
    return sendJson(res, 200, deleteRecord(body.id, sidFrom(req)));
  }
  if (p === "/record/detail" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    const d = recordDetail(url.searchParams.get("id") || "");
    if (!d) return sendJson(res, 404, { error: "任务不存在（可能已重启）" });
    return sendJson(res, 200, d);
  }
  if (p === "/record/live" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    const st = liveState(url.searchParams.get("id") || "");
    if (!st) return sendJson(res, 404, { error: "任务不存在" });
    return sendJson(res, 200, st);
  }
  if (p === "/record/list" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    return sendJson(res, 200, { items: listRecords() });
  }

  // 打开教室：查状态 → 必要时启动直播 → 取流（对齐移动端网页）
  if (p === "/rooms/open" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const equipmentId = url.searchParams.get("id");
    if (!equipmentId) return sendJson(res, 400, { error: "缺少 id" });
    const schoolId = url.searchParams.get("schoolId") || "0";
    try {
      const r = await openRoom(session.client, { equipmentId, schoolId });
      log(`开教室 ${equipmentId.slice(-6)} → ok=${r.ok} started=${r.started} status=${r.status}`);
      return sendJson(res, 200, r);
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 首页聚合：学校数 / 今日场次 / 在播教室数
  if (p === "/home/summary" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    try {
      if (url.searchParams.get("refresh") === "1") clearSummaryCache();
      const data = await homeSummary(session.client);
      return sendJson(res, 200, data);
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 取流诊断：返回平台各接口的原始返回（排障用）
  if (p === "/rooms/probe" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const id = url.searchParams.get("id");
    if (!id) return sendJson(res, 400, { error: "缺少 id" });
    try {
      return sendJson(res, 200, await probeRoom(session.client, {
        id,
        schoolId: url.searchParams.get("schoolId") || "0",
      }));
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 单个教室各路信号健康（选音频源用）
  if (p === "/rooms/signals" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const id = url.searchParams.get("id");
    if (!id) return sendJson(res, 400, { error: "缺少 id" });
    try {
      const signals = await roomSignals(session.client, id, url.searchParams.get("schoolId") || "0");
      return sendJson(res, 200, { signals });
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 版本检查（客户端自动升级）
  if (p === "/app/latest" && req.method === "GET") {
    // 同上：检查更新不需要登录
    const local = localPackageInfo();
    let remote = null;
    try {
      remote = await latestRelease();
    } catch {
      remote = null;
    }
    if (!local.version && !remote) {
      return sendJson(res, 502, { error: "无法获取版本信息" });
    }
    // 以本地包版本为准（能下载的才算数），没有本地包时退回 GitHub 版本
    const version = local.version || remote?.version || "";
    return sendJson(res, 200, {
      version,
      name: remote?.name || `在线巡课客户端 v${version}`,
      notes: remote?.notes || "",
      page: remote?.page || null,
      platforms: local.platforms,
      assets: Object.fromEntries(
        (local.platforms.length ? local.platforms : Object.keys(local.files || {})).map((k) => [
          k,
          `/app/download?platform=${k}`,
        ]),
      ),
    });
  }

  // 安装包下载中转：避免客户端直连 GitHub（国内不稳，且 iOS 可能拿到非二进制）
  if (p === "/app/download" && req.method === "GET") {
    // 升级包是公开的静态文件：只要访问口令正确就能下，不要求登录会话
    const platform = url.searchParams.get("platform") || "";
    const version = url.searchParams.get("version") || latestLocalVersion();
    if (!version) return sendJson(res, 404, { error: "服务器上还没有安装包" });
    const file = packagePath(version, platform);
    if (!file) return sendJson(res, 404, { error: `v${version} 没有 ${platform} 安装包` });
    const stat = fs.statSync(file);
    res.writeHead(200, {
      "Content-Type": "application/octet-stream",
      "Content-Length": stat.size,
      "Content-Disposition": `attachment; filename="${path.basename(file)}"`,
      "Accept-Ranges": "bytes",
    });
    log(`下载安装包 ${platform} v${version}（${Math.round(stat.size / 1048576)}MB）`);
    return fs.createReadStream(file).pipe(res);
  }

  // 服务状态（可观测性）
  if (p === "/status" && req.method === "GET") {
    if (!requireSession(req, res)) return;
    const recs = listRecords();
    const totalBytes = recs.reduce((a, b) => a + (b.bytes || 0), 0);
    const now = Date.now();
    const active = recs.filter((r) => r.status === "recording").length;
    return sendJson(res, 200, {
      uptime_s: Math.round(process.uptime()),
      version: SERVER_VERSION,
      platform: PLATFORM_BASE,
      asr: asr.provider,
      asrConfigured: !!(process.env.IFLYTEK_APPID && process.env.IFLYTEK_APIKEY),
      llmConfigured: !!process.env.DEEPSEEK_KEY,
      scoreBin: !!process.env.SCORE_BIN,
      sessions: sessions.size,
      sessionMaxAge_h: Math.round(SESSION_MAX_AGE_MS / 3600000),
      records: { count: recs.length, recording: active, totalMb: Math.round(totalBytes / 1048576) },
      storage: recordStorage(),
      recentErrors: recentErrors.slice(-10),
      uptimeTip: new Date(now).toISOString(),
    });
  }

  // 批量学校统计：教室数 + 推流正常数（客户端分批调用，比逐校快很多）
  if (p === "/schools/stats" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const ids = (url.searchParams.get("ids") || "").split(",").map((x) => x.trim()).filter(Boolean).slice(0, 20);
    if (!ids.length) return sendJson(res, 400, { error: "缺少 ids" });
    try {
      return sendJson(res, 200, await schoolsStats(session.client, ids));
    } catch (e) {
      if (session.client.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 学校概览：每所学校有多少教室（用于学校列表排序与筛选）
  if (p === "/schools/overview" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    try {
      const data = await schoolOverview(session.client);
      if (session.client.tokenInvalid || data?.authError) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 200, data);
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 教室推流健康（每个教室能否拉到流）
  if (p === "/rooms/health" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const schoolId = url.searchParams.get("schoolId");
    if (!schoolId) return sendJson(res, 400, { error: "缺少 schoolId" });
    try {
      if (url.searchParams.get("refresh") === "1") clearHealthCache(schoolId);
      return sendJson(res, 200, await schoolRoomHealth(session.client, schoolId));
    } catch (e) {
      if (session.client.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 教室信号质量：按 3/2/1/0 路正常分组
  if (p === "/rooms/quality" && req.method === "GET") {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const schoolId = url.searchParams.get("schoolId");
    if (!schoolId) return sendJson(res, 400, { error: "缺少 schoolId" });
    try {
      if (url.searchParams.get("refresh") === "1") clearQualityCache(schoolId);
      const ids = (url.searchParams.get("ids") || "").split(",").map((x) => x.trim()).filter(Boolean);
      const data = ids.length
        ? await roomQualityBatch(session.client, schoolId, ids.slice(0, 10))
        : await roomQuality(session.client, schoolId);
      return sendJson(res, 200, data);
    } catch (e) {
      if (typeof session !== "undefined" && session?.client?.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  // 平台接口代理：/api/edu-live/... → PLATFORM_BASE/edu-live/...
  if (p.startsWith("/api/")) {
    const sid = sidFrom(req);
    const session = sid ? sessions.get(sid) : null;
    if (!session) return sendJson(res, 401, { error: "会话无效或已过期" });
    const target = p.slice("/api/".length) + (url.search || "");
    const method = req.method || "GET";
    const body = method === "GET" || method === "HEAD" ? undefined : await readBody(req);
    const headers = {};
    const ct = req.headers["content-type"];
    if (ct) headers["Content-Type"] = ct;

    try {
      const upstream = await session.client.withAuth(target, { method, body, headers });
      const ab = Buffer.from(await upstream.arrayBuffer());
      res.writeHead(upstream.status, {
        "Content-Type": upstream.headers.get("content-type") || "application/octet-stream",
        "Content-Length": ab.length,
      });
      return res.end(ab);
    } catch (e) {
      if (session.client.tokenInvalid) {
        sessions.delete(sidFrom(req));
        return sendJson(res, 401, { error: "登录状态已失效，请重新登录" });
      }
      return sendJson(res, 502, { error: String(e.message || e) });
    }
  }

  sendJson(res, 404, { error: "not found" });
}

// ---------- 启动 ----------

async function main() {
  // 开发便利：允许用已有 token 预置会话（仅当显式设置 BFF_SEED_TOKEN）
  if (process.env.BFF_SEED_TOKEN) {
    const client = new PlatformClient({ baseUrl: PLATFORM_BASE, guestId: "dev-seed" });
    client.token = process.env.BFF_SEED_TOKEN;
    client._jwtExp(client.token);
    sessions.set("dev-session", { client, createdAt: Date.now(), guestId: "dev-seed" });
    log("已预置 dev-session（BFF_SEED_TOKEN）");
  }

  // 恢复历史录制元数据（转写/打点）
  try {
    const n = loadPersistedRecords();
    if (n) log(`已恢复 ${n} 条历史录制元数据`);
  } catch (e) {
    log(`恢复录制元数据失败：${e.message}`);
  }

  // 录制自动清理：启动时一次，之后每小时
  try {
    const r = cleanupRecords();
    if (r.removed) log(`自动清理：删除 ${r.removed} 个旧录制`);
  } catch (e) {
    log(`清理失败：${e.message}`);
  }
  setInterval(() => {
    try { cleanupRecords(); } catch {}
  }, 3600_000).unref?.();

  // 会话过期清理：避免长期占用与串号
  setInterval(() => {
    const now = Date.now();
    for (const [sid, s] of sessions) {
      if (now - (s.lastUsed || s.createdAt || 0) > SESSION_MAX_AGE_MS) sessions.delete(sid);
    }
  }, 600_000).unref?.();

  const handler = (req, res) => {
    handle(req, res).catch((e) => {
      log("未处理异常:", e.message);
      noteError(`${req.method} ${req.url}: ${e.message}`);
      if (!res.headersSent) sendJson(res, 500, { error: String(e.message || e) });
    });
  };

  // 记录所有 4xx/5xx，供"服务状态"页展示（客户端反馈问题时最有用的信息）
  const noteStatus = (req, res) => {
    const orig = res.writeHead.bind(res);
    res.writeHead = (code, ...rest) => {
      if (code >= 400) noteError(`${code} ${req.method} ${(req.url || "").split("?")[0]}`);
      return orig(code, ...rest);
    };
  };

  if (!HTTP_ONLY) {
    const { key, cert } = ensureCert();
    https.createServer({ key, cert }, (req, res) => { noteStatus(req, res); handler(req, res); }).listen(PORT_HTTPS, () => {
      log(`HTTPS 已启动  https://0.0.0.0:${PORT_HTTPS}  → 平台 ${PLATFORM_BASE}  ASR=${asr.provider}`);
    });
  }
  // HTTP 仅用于本地调试：默认关闭，避免端口冲突与明文暴露
  if (HTTP_ONLY || process.env.BFF_ENABLE_HTTP === "1") {
    const httpServer = http.createServer((req, res) => { noteStatus(req, res); handler(req, res); });
    httpServer.on("error", (e) => log(`HTTP 监听失败（${e.code}），HTTPS 不受影响`));
    httpServer.listen(PORT_HTTP, () => log(`HTTP  已启动  http://0.0.0.0:${PORT_HTTP}`));
  } else {
    log("HTTP 未启用（调试可设 BFF_ENABLE_HTTP=1）");
  }
}

main();
