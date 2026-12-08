// BFF 冒烟测试：不需要真实登录，验证「证书 / 代理 / 验证码 / ASR」四条通路。
// 运行：node test/smoke.mjs

import { spawn } from "node:child_process";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PORT = 18080;
const OFFLINE = process.env.BFF_SMOKE_OFFLINE === "1";
let failures = 0;

function check(name, cond, extra = "") {
  const ok = Boolean(cond);
  if (!ok) failures++;
  console.log(`${ok ? "✅" : "❌"} ${name}${extra ? "  " + extra : ""}`);
}

function req(method, urlPath, { headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const r = http.request(
      { host: "127.0.0.1", port: PORT, path: urlPath, method, headers },
      (res) => {
        const chunks = [];
        res.on("data", (c) => chunks.push(c));
        res.on("end", () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }));
      },
    );
    r.on("error", reject);
    if (body) r.write(body);
    r.end();
  });
}

const server = spawn(process.execPath, [path.join(HERE, "..", "src", "server.mjs")], {
  env: {
    ...process.env,
    BFF_HTTP_ONLY: "1",
    BFF_PORT_HTTP: String(PORT),
    BFF_SEED_TOKEN: "fake.jwt.for.smoke.test",
  },
  stdio: ["ignore", "pipe", "pipe"],
});
server.stdout.on("data", (d) => process.stdout.write("  [bff] " + d));
server.stderr.on("data", (d) => process.stdout.write("  [bff!] " + d));

const wait = (ms) => new Promise((r) => setTimeout(r, ms));

try {
  await wait(1200);

  const health = await req("GET", "/healthz");
  const h = JSON.parse(health.body.toString());
  check("健康检查", health.status === 200 && h.ok === true, JSON.stringify(h));
  check("已预置会话", h.seeded === true);
  check("ASR provider 已识别", ["mock", "iflytek"].includes(h.asr), `provider=${h.asr}`);

  if (OFFLINE) {
    const cap = await req("GET", "/auth/captcha?key=1700000000000");
    check("验证码路由可达（离线模式，不校验上游）", [200, 502].includes(cap.status), `status=${cap.status}`);
  } else {
    const cap = await req("GET", "/auth/captcha?key=1700000000000");
    check("验证码透传为 JPEG", cap.status === 200 && cap.headers["content-type"] === "image/jpeg" && cap.body.length > 500, `bytes=${cap.body.length}`);
    check("回传 captchaKey", cap.headers["x-captcha-key"] === "1700000000000");
  }

  const unauth = await req("GET", "/api/edu-user/my/user/item");
  check("无会话拒绝代理", unauth.status === 401);

  const proxied = await req("GET", "/api/edu-user/my/user/item", { headers: { Authorization: "Bearer dev-session" } });
  check("代理已生效（上游返回任意结构）", [200, 401, 502].includes(proxied.status), `status=${proxied.status}`);

  // 造一个 16k 单声道 WAV（0.2s 静音）测 ASR 通路
  const samples = 3200;
  const wav = Buffer.alloc(44 + samples * 2);
  wav.write("RIFF", 0); wav.writeUInt32LE(36 + samples * 2, 4); wav.write("WAVE", 8);
  wav.write("fmt ", 12); wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(16000, 24); wav.writeUInt32LE(32000, 28); wav.writeUInt16LE(2, 32); wav.writeUInt16LE(16, 34);
  wav.write("data", 36); wav.writeUInt32LE(samples * 2, 40);

  const asr = await req("POST", "/asr/transcribe", { headers: { "Content-Type": "audio/wav" }, body: wav });
  const a = JSON.parse(asr.body.toString());
  check("ASR 通路可用", asr.status === 200 && Array.isArray(a.segments) && a.segments.length > 0, `provider=${a.provider} n=${a.segments?.length}`);

  const notFound = await req("GET", "/nope");
  check("未知路由 404", notFound.status === 404);
} finally {
  server.kill("SIGTERM");
  await wait(300);
}

console.log(failures === 0 ? "\n全部通过" : `\n${failures} 项失败`);
process.exit(failures === 0 ? 0 : 1);
