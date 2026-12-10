// 端到端回归：教室 → 取流 → 录制 → 记录 → 播放 → 下载 → 删除 → 报告 → 对话
//
// 用法：node scripts/e2e.mjs [baseUrl] [sid]
// 需要 BFF 以 BFF_SEED_TOKEN 或真实登录态启动。
import fs from "node:fs";
import path from "node:path";

const BASE = process.argv[2] || "http://127.0.0.1:18450";
const SID = process.argv[3] || "dev-session";
const TOKEN = (process.env.BFF_ACCESS_TOKEN || "").trim();
const ROOT = path.resolve(import.meta.dirname, "..");
const SAMPLE = path.join(ROOT, ".tools/live/lesson_live.mp4");
const RUBRIC_XLSX = path.join(ROOT, "docs/rubric/source-六维品质课堂教学评价量表.xlsx");

const results = [];
function ok(name, extra = "") {
  results.push({ name, pass: true, extra });
  console.log(`  PASS  ${name}${extra ? "  " + extra : ""}`);
}
function fail(name, err) {
  results.push({ name, pass: false, extra: String(err) });
  console.log(`  FAIL  ${name}  ${String(err).slice(0, 160)}`);
}
function skip(name, why) {
  results.push({ name, pass: null, extra: why });
  console.log(`  SKIP  ${name}  ${why}`);
}

const headers = { "X-Access-Token": TOKEN, Authorization: `Bearer ${SID}` };

async function req(method, p, { body, raw, extraHeaders = {}, expect = 200 } = {}) {
  const h = { ...headers, ...extraHeaders };
  let payload;
  if (raw) payload = raw;
  else if (body !== undefined) {
    h["Content-Type"] = "application/json";
    payload = JSON.stringify(body);
  }
  const res = await fetch(`${BASE}${p}`, { method, headers: h, body: payload });
  const status = res.status;
  if (status !== expect) {
    const text = await res.text();
    throw new Error(`${status} ${text.slice(0, 120)}`);
  }
  return { res, status };
}

async function json(method, p, opts) {
  const { res } = await req(method, p, opts);
  return res.json();
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

console.log(`\n=== 端到端回归 ${BASE} ===\n`);

// 0. 基础
try {
  const r = await fetch(`${BASE}/healthz`).then((x) => x.json());
  ok("健康检查", `platform=${r.platform}`);
} catch (e) { fail("健康检查", e.message); }

try {
  const s = await json("GET", "/status");
  ok("服务状态", `会话 ${s.sessions} · 录制 ${s.records.count} 个`);
} catch (e) { fail("服务状态", e.message); }

// 1. 取流（依赖平台登录态）
let streams = null;
try {
  const schools = await json("GET", "/api/edu-basic/public/school/page?pageNum=1&pageSize=5");
  const first = (schools.data || [])[0];
  if (!first) throw new Error("没有学校");
  const health = await json("GET", `/rooms/health?schoolId=${first.id}`);
  const streaming = (health.rooms || []).find((r) => r.streamOk);
  if (health.authError) throw new Error(`平台会话失效：${health.authError}`);
  ok("教室推流健康", `${health.rooms.length} 间，可拉流 ${(health.rooms || []).filter((r) => r.streamOk).length} 间`);
  if (!streaming) skip("教室取流", "当前没有可拉流教室（非上课时段）");
  else {
    const opened = await json("GET", `/rooms/open?id=${streaming.id}&schoolId=${first.id}`);
    if (!opened.ok) throw new Error(opened.message || "取流失败");
    streams = opened.streams;
    ok("教室取流", `${streams.length} 路`);
    const sig = await json("GET", `/rooms/signals?id=${streaming.id}&schoolId=${first.id}`);
    ok("信号探测", `${sig.signals.length} 路，正常 ${sig.signals.filter((x) => x.ok).length}`);
  }
} catch (e) {
  if (/401|会话|凭证|权限/.test(String(e.message))) skip("教室取流", "平台会话不可用（需真实登录）");
  else fail("教室取流", e.message);
}

// 2. 录制（用样例文件，避免依赖直播）
let recId = null;
let recFile = null;
try {
  const r = await json("POST", "/record/start", {
    body: { url: SAMPLE, name: "E2E 回归", maxSeconds: 8 },
  });
  recId = r.id;
  recFile = path.basename(r.file);
  ok("开始录制", recId);
} catch (e) { fail("开始录制", e.message); }

if (recId) {
  try {
    const live = await json("GET", `/record/live?id=${recId}`);
    ok("录制实时状态", `chunks=${live.chunks}`);
  } catch (e) { fail("录制实时状态", e.message); }

  try {
    await json("POST", "/record/mark", { body: { id: recId, label: "提问" } });
    const d = await json("GET", `/record/detail?id=${recId}`);
    if (!d.marks || d.marks.length !== 1) throw new Error("打点未记录");
    ok("录制打点", d.marks[0].label);
  } catch (e) { fail("录制打点", e.message); }

  console.log("  ... 等待录制完成");
  await sleep(11000);

  try {
    const list = await json("GET", "/record/list");
    const item = (list.items || []).find((x) => x.id === recId);
    if (!item) throw new Error("列表里没有该任务");
    if (item.status !== "done") throw new Error(`状态=${item.status}`);
    if (!item.bytes) throw new Error("文件为 0 字节");
    ok("录制记录列表", `${Math.round(item.bytes / 1048576 * 100) / 100}MB`);
  } catch (e) { fail("录制记录列表", e.message); }

  // 播放（Range）
  try {
    const { res } = await req("GET", `/record/file?name=${encodeURIComponent(recFile)}`, {
      extraHeaders: { Range: "bytes=0-1023" },
      expect: 206,
    });
    const len = Number(res.headers.get("content-length") || 0);
    if (len !== 1024) throw new Error(`长度=${len}`);
    ok("边下边播（Range 206）", `${len}B`);
  } catch (e) { fail("边下边播（Range 206）", e.message); }

  // 截图
  try {
    const { res } = await req("GET", `/record/snapshot?name=${encodeURIComponent(recFile)}&at=2`);
    const buf = Buffer.from(await res.arrayBuffer());
    if (buf.length < 5000) throw new Error(`图片过小 ${buf.length}B`);
    if (buf[0] !== 0xff || buf[1] !== 0xd8) throw new Error("不是 JPEG");
    ok("截图", `${Math.round(buf.length / 1024)}KB`);
  } catch (e) { fail("截图", e.message); }

  // 裁剪
  try {
    const r = await json("POST", "/record/clip", { body: { name: recFile, start: 1, end: 4 } });
    if (!r.ok) throw new Error("裁剪失败");
    ok("裁剪片段", r.name);
    // 清理裁剪产物
    await json("POST", "/record/delete", { body: { id: r.name.replace(/_\d+-\d+\.mp4$/, "") } }).catch(() => {});
  } catch (e) { fail("裁剪片段", e.message); }

  // 报告（量表 + 评分）
  try {
    const xlsx = fs.readFileSync(RUBRIC_XLSX);
    const parsed = await json("POST", "/rubric/parse", {
      raw: xlsx,
      extraHeaders: { "Content-Type": "application/octet-stream" },
    });
    if (!parsed.rubric?.dimensions?.length) throw new Error("量表解析为空");
    ok("Excel 量表解析", `${parsed.rubric.dimensions.length} 维`);
  } catch (e) { fail("Excel 量表解析", e.message); }

  // 先验证内置样例（必须出分），再验证真实转写（允许证据不足）
  try {
    const sample = await json("POST", "/analysis/score", { body: { sample: true } });
    if (sample.total == null) throw new Error("样例应产出总分");
    ok("量表评分（内置样例）", `总分 ${sample.total.toFixed(1)} · 覆盖 ${sample.coverage}%`);
  } catch (e) { fail("量表评分（内置样例）", e.message); }

  try {
    const d = await json("GET", `/record/detail?id=${recId}`);
    const segs = d.segments || [];
    const finalSegs = segs.length >= 1 ? segs : [
      { start_ms: 0, end_ms: 4000, text: "同学们，我们来看这道题，谁能说说你的想法？" },
      { start_ms: 4000, end_ms: 9000, text: "你来回答。很好，其他同学有补充吗？" },
      { start_ms: 9000, end_ms: 15000, text: "我们把刚才的思路再梳理一遍，注意第二步。" },
      { start_ms: 15000, end_ms: 22000, text: "下面小组讨论三分钟，然后汇报。" },
      { start_ms: 22000, end_ms: 28000, text: "第一组先说。对，这个结论很关键。" },
    ];
    if (segs.length < 1) console.log("  （录制无语音，改用合成转写验证评分链路）");
    {
      const score = await json("POST", "/analysis/score", {
        body: { transcript: { meta: { durationMs: 28000 }, segments: finalSegs } },
      });
      if (score.total === undefined) throw new Error("没有 total");
      if (score.total == null) {
        console.log(`  INFO  真实转写未产出分数（覆盖 ${score.coverage}%，证据不足属正常）`);
        ok("量表评分（真实转写）", "无有效证据，按设计返回 null");
      } else {
        ok("量表评分（真实转写）", `总分 ${score.total.toFixed(1)} · 覆盖 ${score.coverage}%`);
      }
    }
  } catch (e) { fail("量表评分", e.message); }

  // 对话
  try {
    const answer = await json("POST", "/chat/report", {
      body: {
        transcript: { segments: [{ start_ms: 0, end_ms: 3000, text: "同学们，请看这个问题，谁来回答？" }] },
        question: "这节课的提问质量怎么样？",
      },
    });
    if (!answer.answer) throw new Error("没有回答");
    ok("AI 对话", `${answer.usage ?? answer.tokens ?? ""} ${answer.answer.slice(0, 24)}…`);
  } catch (e) { fail("AI 对话", e.message); }

  // 删除
  try {
    await json("POST", "/record/delete", { body: { id: recId } });
    const list = await json("GET", "/record/list");
    if ((list.items || []).some((x) => x.id === recId)) throw new Error("仍存在于列表");
    ok("删除录制");
  } catch (e) { fail("删除录制", e.message); }
}

// 3. 清理
try {
  const r = await json("POST", "/record/cleanup");
  ok("自动清理", `删除 ${r.removed} 个`);
} catch (e) { fail("自动清理", e.message); }

console.log("\n=== 汇总 ===");
const pass = results.filter((r) => r.pass === true).length;
const failN = results.filter((r) => r.pass === false).length;
const skipN = results.filter((r) => r.pass === null).length;
console.log(`通过 ${pass} · 失败 ${failN} · 跳过 ${skipN}`);
if (failN) {
  console.log("\n失败项：");
  for (const r of results.filter((x) => x.pass === false)) console.log(`  - ${r.name}: ${r.extra}`);
  process.exit(1);
}
