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
export async function transcribePcm({ pcm, appId, apiKey, apiSecret, timeoutMs = 60000 }) {
  const date = new Date().toUTCString();
  const url = buildSignedUrl({ apiKey, apiSecret, date });
  const ws = new WebSocket(url);

  return await new Promise((resolve, reject) => {
    const chunks = [];
    let settled = false;
    const timer = setTimeout(() => {
      if (!settled) {
        settled = true;
        try { ws.close(); } catch {}
        reject(new Error("讯飞识别超时"));
      }
    }, timeoutMs);

    const finish = (err, data) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { ws.close(); } catch {}
      err ? reject(err) : resolve(data);
    };

    ws.onopen = () => {
      const FRAME = 12800; // 40ms @16k/16bit
      let offset = 0;
      const send = () => {
        if (offset >= pcm.length) {
          ws.send(JSON.stringify({ data: { status: 2, format: "audio/L16;rate=16000", encoding: "raw", audio: "" } }));
          return;
        }
        const end = Math.min(offset + FRAME, pcm.length);
        const isFirst = offset === 0;
        ws.send(
          JSON.stringify({
            ...(isFirst
              ? { common: { app_id: appId }, business: { language: "zh_cn", domain: "iat", accent: "mandarin", vad_eos: 3000, dwa: "wpgs" } }
              : {}),
            data: {
              status: isFirst ? 0 : 1,
              format: "audio/L16;rate=16000",
              encoding: "raw",
              audio: pcm.subarray(offset, end).toString("base64"),
            },
          }),
        );
        offset = end;
        setTimeout(send, 40);
      };
      send();
    };

    ws.onmessage = (ev) => {
      let msg;
      try { msg = JSON.parse(ev.data); } catch { return; }
      if (msg.code !== 0) return finish(new Error(`讯飞错误 ${msg.code}: ${msg.message}`));
      const ws_ = msg.data?.result?.ws || [];
      for (const w of ws_) chunks.push((w.cw || []).map((c) => c.w).join(""));
      if (msg.data?.status === 2) {
        finish(null, [{ start_ms: 0, end_ms: 0, text: chunks.join("") }]);
      }
    };

    ws.onerror = () => finish(new Error("讯飞 WebSocket 连接失败"));
    ws.onclose = () => finish(new Error("讯飞连接提前关闭"));
  });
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

export function asrConfigFromEnv() {
  const appId = process.env.IFLYTEK_APPID;
  const apiKey = process.env.IFLYTEK_APIKEY;
  const apiSecret = process.env.IFLYTEK_APISECRET;
  return appId && apiKey && apiSecret
    ? { provider: "iflytek", appId, apiKey, apiSecret }
    : { provider: "mock" };
}
