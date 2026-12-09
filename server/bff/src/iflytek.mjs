// 讯飞语音听写（IAT，实时流式）接入。
//
// 协议要点（官方 IAT WebSocket）：
//   签名串 = "host: <host>\ndate: <RFC1123>\nGET <path> HTTP/1.1"
//   sig    = base64( HMAC-SHA256(apiSecret, 签名串) )
//   auth   = 'api_key="<key>", algorithm="hmac-sha256", headers="host date request-line", signature="<sig>"'
//   url    = wss://<host><path>?authorization=<base64(auth)>&date=<date>&host=<host>
//
// 无密钥时自动降级为 mock，保证链路可跑、可测。

import crypto from "node:crypto";

const HOST = "iat-api.xfyun.cn";
const PATH = "/v2/iat";

// 录音文件转写大模型（非实时，带精确时间戳）
const FILE_HOST = "https://office-api-ist-dx.iflyaisol.com";

export function buildSignedUrl({ apiKey, apiSecret, date }) {
  const origin = `host: ${HOST}\ndate: ${date}\nGET ${PATH} HTTP/1.1`;
  const sig = crypto.createHmac("sha256", apiSecret).update(origin).digest("base64");
  const auth = `api_key="${apiKey}", algorithm="hmac-sha256", headers="host date request-line", signature="${sig}"`;
  const authorization = Buffer.from(auth, "utf8").toString("base64");
  return (
    `wss://${HOST}${PATH}?authorization=${encodeURIComponent(authorization)}` +
    `&date=${encodeURIComponent(date)}&host=${encodeURIComponent(HOST)}`
  );
}

/** 去掉 WAV 头，取裸 PCM。 */
export function stripWav(buf) {
  if (buf.length > 44 && buf.toString("ascii", 0, 4) === "RIFF") {
    // 找 data chunk
    let off = 12;
    while (off + 8 <= buf.length) {
      const id = buf.toString("ascii", off, off + 4);
      const size = buf.readUInt32LE(off + 4);
      if (id === "data") return buf.subarray(off + 8, off + 8 + size);
      off += 8 + size + (size % 2);
    }
    return buf.subarray(44);
  }
  return buf;
}

/**
 * 流式识别一段 16k/16bit/单声道 PCM。
 * 返回 [{start_ms, end_ms, text}]（当前版本按整段返回，标点由 wpgs 动态修正）。
 */
const BYTES_PER_SEC = 32000; // 16k × 16bit × 单声道

/** 单窗口识别：返回 [{text}]（不保证时间），失败抛错。 */
async function iatOnce(pcm, { appId, apiKey, apiSecret, timeoutMs }) {
  const date = new Date().toUTCString();
  const url = buildSignedUrl({ apiKey, apiSecret, date });
  const ws = new WebSocket(url);

  return await new Promise((resolve, reject) => {
    const parts = [];
    let settled = false;
    const timer = setTimeout(() => {
      if (!settled) { settled = true; try { ws.close(); } catch {} ; reject(new Error("讯飞识别超时")); }
    }, timeoutMs);

    const finish = (err) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { ws.close(); } catch {}
      err ? reject(err) : resolve(parts.filter(Boolean));
    };

    ws.onopen = () => {
      const FRAME = 12800; // 0.4s
      let offset = 0;
      const send = () => {
        if (offset >= pcm.length) {
          ws.send(JSON.stringify({ data: { status: 2, format: "audio/L16;rate=16000", encoding: "raw", audio: "" } }));
          return;
        }
        const end = Math.min(offset + FRAME, pcm.length);
        const isFirst = offset === 0;
        ws.send(JSON.stringify({
          ...(isFirst ? { common: { app_id: appId }, business: { language: "zh_cn", domain: "iat", accent: "mandarin", vad_eos: 3000 } } : {}),
          data: { status: isFirst ? 0 : 1, format: "audio/L16;rate=16000", encoding: "raw",
                  audio: pcm.subarray(offset, end).toString("base64") },
        }));
        offset = end;
        setTimeout(send, 20);
      };
      send();
    };

    ws.onmessage = (ev) => {
      let msg;
      try { msg = JSON.parse(ev.data); } catch { return; }
      if (msg.code !== 0) return finish(new Error(`讯飞错误 ${msg.code}: ${msg.message}`));
      const text = (msg.data?.result?.ws || []).map((w) => (w.cw || []).map((c) => c.w).join("")).join("");
      if (text) parts.push(text);
      if (msg.data?.status === 2) finish(null);
    };
    ws.onerror = () => finish(new Error("讯飞 WebSocket 连接失败"));
    ws.onclose = () => finish(null);
  });
}

/**
 * 长音频转写：按窗口切片识别，避免"发送速度远快于实时"导致时间戳塌缩。
 *
 * - 每窗口默认 60s（IAT 单次上限 60s）；
 * - 窗口内按字数比例分配时间（误差上限 = 窗口长度，远小于整段）；
 * - 窗口之间串行，单窗口 2~4s，45 分钟课堂约 3~5 分钟出结果。
 */
export async function transcribePcm({ pcm, appId, apiKey, apiSecret, windowSec = 60, concurrency = 2 }) {
  const windowBytes = windowSec * BYTES_PER_SEC;
  const windows = [];
  for (let off = 0; off < pcm.length; off += windowBytes) {
    windows.push({ startBytes: off, data: pcm.subarray(off, Math.min(off + windowBytes, pcm.length)) });
  }

  const results = new Array(windows.length);
  let cursor = 0;
  const worker = async () => {
    while (cursor < windows.length) {
      const i = cursor++;
      const w = windows[i];
      try {
        const parts = await iatOnce(w.data, { appId, apiKey, apiSecret, timeoutMs: 180000 });
        results[i] = parts;
      } catch (e) {
        results[i] = [];
        if (i === 0) throw e;
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(concurrency, windows.length) }, worker));

  // 拼接 + 按字数分配时间
  const segments = [];
  for (let i = 0; i < windows.length; i++) {
    const texts = (results[i] || []).join("，").replace(/，{2,}/g, "，");
    if (!texts.trim()) continue;
    const base = Math.round((windows[i].startBytes / BYTES_PER_SEC) * 1000);
    const spanMs = Math.round((windows[i].data.length / BYTES_PER_SEC) * 1000);
    // 按标点切句，再按字数比例分配
    // 识别结果常缺句读：先按标点切，再把过短的合并，保证锚点粒度约 15-40 字
    const pieces = texts.split(/(?<=[。！？；，])/).map((x) => x.trim()).filter(Boolean);
    const sentences = [];
    for (const pce of pieces) {
      const last = sentences[sentences.length - 1];
      if (last !== undefined && (last.length < 15 || pce.replace(/[，。！？；]/g, "").length < 8)) {
        sentences[sentences.length - 1] = last + pce;
      } else {
        sentences.push(pce);
      }
    }
    const total = sentences.reduce((n, x) => n + x.length, 0) || 1;
    let acc = 0;
    for (const s of sentences) {
      const start = base + Math.round((acc / total) * spanMs);
      acc += s.length;
      const end = base + Math.round((acc / total) * spanMs);
      segments.push({ start_ms: start, end_ms: Math.max(start + 1, end), text: s });
    }
  }
  if (!segments.length) throw new Error("讯飞未返回有效文本");
  return segments;
}

/** 无密钥时的假识别：返回一段固定课堂文本，便于端到端联调。 */
export function mockTranscribe(durationMs = 2400000) {
  const lines = [
    "同学们，上节课我们认识了三角形，谁能说一说三角形按角可以分成哪几类？",
    "锐角三角形、直角三角形、钝角三角形。",
    "今天我们要研究三角形的一个秘密，请拿出学具袋里的三个三角形量一量内角。",
    "为什么会有误差？想一想，量角器准不准，读数有没有偏差？",
    "能不能不用量角器，用别的方法证明三个角加起来是一百八十度？",
    "非常精彩！把三个角拼成一个平角，就说明内角和是一百八十度。",
    "今天你有什么收获？",
  ];
  const step = Math.floor(durationMs / (lines.length + 1));
  return lines.map((t, i) => ({
    start_ms: step * i,
    end_ms: step * (i + 1) - 1000,
    speaker: i % 2 === 0 ? "teacher" : "student",
    text: t,
  }));
}

// ---------- 录音文件转写大模型 ----------

function dateTime0800() {
  const d = new Date(Date.now() + 8 * 3600 * 1000);
  const p = (n) => String(n).padStart(2, "0");
  return `${d.getUTCFullYear()}-${p(d.getUTCMonth() + 1)}-${p(d.getUTCDate())}T${p(d.getUTCHours())}:${p(d.getUTCMinutes())}:${p(d.getUTCSeconds())}+0800`;
}

function random16() {
  const alnum = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
  let s = "";
  for (let i = 0; i < 16; i++) s += alnum[Math.floor(Math.random() * alnum.length)];
  return s;
}

/**
 * 签名：参数按键名排序 → key=urlencode(value) 用 & 连接 → HMAC-SHA1(secret) → base64。
 * 注意：签名只放请求头，**不要**拼进 query（实测放 query 会 signature is error）。
 */
export function signFileParams(params, apiSecret) {
  const base = Object.keys(params)
    .filter((k) => k !== "signature")
    .sort()
    .filter((k) => params[k] !== undefined && params[k] !== null && params[k] !== "")
    .map((k) => `${k}=${encodeURIComponent(params[k])}`)
    .join("&");
  return crypto.createHmac("sha1", apiSecret).update(base).digest("base64");
}

/** 从 WAV 头推算时长（毫秒），拿不到返回 null。 */
export function wavDurationMs(buf) {
  if (buf.length < 44 || buf.toString("ascii", 0, 4) !== "RIFF") return null;
  const byteRate = buf.readUInt32LE(28);
  if (!byteRate) return null;
  let off = 12;
  while (off + 8 <= buf.length) {
    const id = buf.toString("ascii", off, off + 4);
    const size = buf.readUInt32LE(off + 4);
    if (id === "data") return Math.round((Math.min(size, buf.length - off - 8) / byteRate) * 1000);
    off += 8 + size + (size % 2);
  }
  return null;
}

function qs(params) {
  return Object.entries(params)
    .map(([k, v]) => `${k}=${encodeURIComponent(v)}`)
    .join("&");
}

/**
 * 长音频转写（≤5 小时 / ≤500MB）。
 * 返回 [{start_ms, end_ms, text}]，时间戳来自讯飞原生 st.bg/st.ed（毫秒）。
 */
export async function transcribeFile({
  buffer,
  fileName = "lesson.wav",
  appId,
  apiKey,
  apiSecret,
  language = "autodialect",
  pd = "edu",
  durationMs,
  timeoutMs = 600000,
  pollMs = 3000,
}) {
  const params = {
    appId,
    accessKeyId: apiKey,
    dateTime: dateTime0800(),
    signatureRandom: random16(),
    fileSize: String(buffer.length),
    fileName,
    language,
  };
  if (pd) params.pd = pd;
  const dur = durationMs ?? wavDurationMs(buffer);
  if (dur) params.duration = String(Math.round(dur));
  else params.durationCheckDisable = "true";

  const up = await fetch(`${FILE_HOST}/v2/upload?${qs(params)}`, {
    method: "POST",
    headers: { "Content-Type": "application/octet-stream", signature: signFileParams(params, apiSecret) },
    body: buffer,
  });
  const uj = await up.json();
  if (uj.code !== "000000") throw new Error(`转写上传失败 ${uj.code}: ${uj.descInfo}`);
  const orderId = uj.content.orderId;

  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, pollMs));
    const gp = { accessKeyId: apiKey, dateTime: dateTime0800(), signatureRandom: params.signatureRandom, orderId, resultType: "transfer" };
    const r = await fetch(`${FILE_HOST}/v2/getResult?${qs(gp)}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", signature: signFileParams(gp, apiSecret) },
      body: "{}",
    });
    const j = await r.json();
    if (j.code !== "000000") throw new Error(`查询失败 ${j.code}: ${j.descInfo}`);
    const status = j.content?.orderInfo?.status;
    if (status === 4) return parseFileResult(j.content.orderResult);
    if (status === -1) throw new Error(`转写失败: ${JSON.stringify(j.content?.orderInfo || {})}`);
  }
  throw new Error("转写超时");
}

/** 解析 orderResult：lattice[].json_1best.st.{bg,ed,rt[].ws[].cw[].w} */
export function parseFileResult(orderResult) {
  const outer = typeof orderResult === "string" ? JSON.parse(orderResult) : orderResult;
  const segments = [];
  for (const item of outer.lattice || []) {
    const inner = typeof item.json_1best === "string" ? JSON.parse(item.json_1best) : item.json_1best;
    const st = inner?.st;
    if (!st) continue;
    const text = (st.rt || [])
      .map((rt) => (rt.ws || []).map((w) => (w.cw || []).map((c) => c.w).join("")).join(""))
      .join("");
    const start = Number(st.bg);
    const end = Number(st.ed);
    if (text.trim() && Number.isFinite(start) && Number.isFinite(end)) {
      segments.push({ start_ms: start, end_ms: end, text: text.trim() });
    }
  }
  return segments;
}

/** 给裸 PCM 套一个 16k/16bit/单声道 WAV 头。 */
export function pcmToWav(pcm) {
  const h = Buffer.alloc(44);
  h.write("RIFF", 0);
  h.writeUInt32LE(36 + pcm.length, 4);
  h.write("WAVE", 8);
  h.write("fmt ", 12);
  h.writeUInt32LE(16, 16);
  h.writeUInt16LE(1, 20);
  h.writeUInt16LE(1, 22);
  h.writeUInt32LE(16000, 24);
  h.writeUInt32LE(32000, 28);
  h.writeUInt16LE(2, 32);
  h.writeUInt16LE(16, 34);
  h.write("data", 36);
  h.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([h, pcm]);
}

/**
 * 分块转写：课堂里"学生齐读 / 嘈杂"的片段会让整段识别失败（failType 6），
 * 因此切成若干分钟块分别提交，失败块跳过并在结果中报告。
 */
export async function transcribeFileChunked({
  buffer,
  fileName = "lesson.wav",
  chunkSec = 120,
  concurrency = 2,
  onProgress,
  ...rest
}) {
  const pcm = stripWav(buffer);
  const bytesPerSec = 32000;
  const chunkBytes = chunkSec * bytesPerSec;
  const chunks = [];
  for (let off = 0; off < pcm.length; off += chunkBytes) {
    chunks.push({ startBytes: off, data: pcm.subarray(off, Math.min(off + chunkBytes, pcm.length)) });
  }

  const results = new Array(chunks.length).fill(null);
  const errors = new Array(chunks.length).fill(null);
  let cursor = 0;
  const worker = async () => {
    while (cursor < chunks.length) {
      const i = cursor++;
      const c = chunks[i];
      try {
        const segs = await transcribeFile({
          ...rest,
          buffer: pcmToWav(c.data),
          fileName,
          durationMs: Math.round((c.data.length / bytesPerSec) * 1000),
          pollMs: 2000,
        });
        const offset = Math.round((c.startBytes / bytesPerSec) * 1000);
        results[i] = segs.map((x) => ({ ...x, start_ms: x.start_ms + offset, end_ms: x.end_ms + offset }));
      } catch (e) {
        errors[i] = e.message;
      }
      onProgress?.(i, chunks.length);
    }
  };
  await Promise.all(Array.from({ length: Math.min(concurrency, chunks.length) }, worker));

  const segments = results.filter(Boolean).flat();
  const failed = errors.filter(Boolean);
  return {
    segments,
    chunks: chunks.length,
    okChunks: results.filter(Boolean).length,
    failedChunks: failed.length,
    failedReasons: failed.slice(0, 3),
  };
}

export function asrConfigFromEnv() {
  const appId = process.env.IFLYTEK_APPID;
  const apiKey = process.env.IFLYTEK_APIKEY;
  const apiSecret = process.env.IFLYTEK_APISECRET;
  return appId && apiKey && apiSecret
    ? { provider: "xfyun-file", appId, apiKey, apiSecret }
    : { provider: "mock" };
}
