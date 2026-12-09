// 课堂分析：Rust 评分引擎（子进程）+ DeepSeek（HTTP）编排。
//
// 分工：
//   Rust  —— 量表解析、提示词构造、硬指标、证据回锚、加权/覆盖率
//   Node  —— LLM 调用、并发、重试、结果组装
//
// 这样打分口径只有一份（Rust），LLM 供应商可替换。

import { execFile } from "node:child_process";
import { promisify } from "node:util";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";

const run = promisify(execFile);

const SCORE_BIN = process.env.SCORE_BIN || "xunke-score";
const DEEPSEEK_URL = process.env.DEEPSEEK_URL || "https://api.deepseek.com/chat/completions";
const DEEPSEEK_MODEL = process.env.DEEPSEEK_MODEL || "deepseek-chat";
const RUBRIC_PATH =
  process.env.RUBRIC_PATH ||
  path.resolve(process.cwd(), "../../docs/rubric/liuwei-v1.json");

const SYSTEM = [
  "你是严谨的课堂教学评价专家。你只根据给定的转写证据评分，不得臆断。",
  "必须输出 JSON，字段：score(0-100 的整数，或 null)、confidence(0-1)、",
  "evidence(数组，每项 {quote:string}，quote 必须是给定片段原文)、",
  "rationale(string)、suggestions(字符串数组)。",
  "若证据不足，score 必须为 null 并说明缺什么证据。",
].join("");

export async function engineAvailable() {
  try {
    await run(SCORE_BIN, ["--help"], { timeout: 5000 });
    return true;
  } catch (e) {
    // 用法错误也会非 0 退出，只要能执行就算可用
    return !/ENOENT/.test(String(e.code || e.message));
  }
}

async function runEngine(args) {
  const { stdout } = await run(SCORE_BIN, args, { maxBuffer: 32 * 1024 * 1024, timeout: 120000 });
  return JSON.parse(stdout);
}

async function askModel(prompt, key) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 120000);
  try {
    const res = await fetch(DEEPSEEK_URL, {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: DEEPSEEK_MODEL,
        messages: [
          { role: "system", content: SYSTEM },
          { role: "user", content: prompt },
        ],
        temperature: 0.2,
        response_format: { type: "json_object" },
        max_tokens: 1500,
      }),
      signal: ctrl.signal,
    });
    if (!res.ok) throw new Error(`模型 HTTP ${res.status}: ${(await res.text()).slice(0, 200)}`);
    const body = await res.json();
    const text = body?.choices?.[0]?.message?.content ?? "";
    return { text, usage: body?.usage ?? null };
  } finally {
    clearTimeout(timer);
  }
}

function extractJson(text) {
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start < 0 || end <= start) throw new Error("模型未返回 JSON");
  return JSON.parse(text.slice(start, end + 1));
}

/** 简单并发池。 */
async function pool(items, limit, worker) {
  const out = new Array(items.length);
  let cursor = 0;
  const runners = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (cursor < items.length) {
      const i = cursor++;
      out[i] = await worker(items[i], i);
    }
  });
  await Promise.all(runners);
  return out;
}

/**
 * 对一份转写做完整评分。
 * @param {{meta?: object, segments: object[]}} transcript
 * @param {string} key DeepSeek API Key
 */
export async function scoreLesson(transcript, key, rubricJson = null) {
  const started = Date.now();
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "xunke-"));
  const trPath = path.join(dir, "transcript.json");
  const draftsPath = path.join(dir, "drafts.json");
  await fs.writeFile(trPath, JSON.stringify(transcript), "utf8");

  // 自定义量表：客户端上传的 JSON 落到临时文件，交给 Rust 引擎解析
  let rubricPath = RUBRIC_PATH;
  if (rubricJson && typeof rubricJson === "object") {
    rubricPath = path.join(dir, "rubric.json");
    await fs.writeFile(rubricPath, JSON.stringify(rubricJson), "utf8");
  }

  try {
    const prompts = await runEngine(["prompts", "--rubric", rubricPath, "--transcript", trPath]);
    let tokens = 0;
    const drafts = {};
    await pool(prompts, 3, async (item) => {
      try {
        const { text, usage } = await askModel(item.prompt, key);
        tokens += usage?.total_tokens ?? 0;
        drafts[item.dimensionId] = { ...extractJson(text), dimensionId: item.dimensionId };
      } catch (e) {
        // 单维度失败不拖垮整份报告，交给引擎判为"证据不足"
        drafts[item.dimensionId] = { score: null, confidence: 0, evidence: [], rationale: `评分失败：${e.message}`, suggestions: [] };
      }
    });

    await fs.writeFile(draftsPath, JSON.stringify(drafts), "utf8");
    const result = await runEngine([
      "aggregate",
      "--rubric",
      rubricPath,
      "--transcript",
      trPath,
      "--drafts",
      draftsPath,
    ]);

    return {
      ...result,
      meta: {
        model: DEEPSEEK_MODEL,
        dimensions: prompts.length,
        tokens,
        elapsedMs: Date.now() - started,
      },
    };
  } finally {
    await fs.rm(dir, { recursive: true, force: true }).catch(() => {});
  }
}
