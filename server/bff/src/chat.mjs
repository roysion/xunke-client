// 报告 AI 对话：以课堂转写为上下文回答问题。
//
// 不把整节课原文塞进模型：先按问题关键词检索相关片段（简易召回），
// 再连同统计指标一起提问，控制 token 与噪声。

const API = process.env.DEEPSEEK_URL || "https://api.deepseek.com/chat/completions";
const MODEL = process.env.DEEPSEEK_MODEL || "deepseek-chat";

function pick(segments, question, limit = 40) {
  const q = String(question || "");
  const keys = q.split(/[\s，。？、!！?,.]+/).filter((w) => w.length >= 2);
  const scored = segments.map((s) => {
    const text = String(s.text || "");
    let hits = 0;
    for (const k of keys) if (text.includes(k)) hits += 1;
    return { s, hits };
  });
  const hitSegs = scored.filter((x) => x.hits > 0).sort((a, b) => b.hits - a.hits).map((x) => x.s);
  const base = hitSegs.length >= 5 ? hitSegs : segments;
  // 均匀抽样，保证覆盖全课
  const step = Math.max(1, Math.floor(base.length / limit));
  return base.filter((_, i) => i % step === 0).slice(0, limit);
}

export async function chatAboutLesson({ segments = [], question, key, metrics = {} }) {
  const chosen = pick(segments, question);
  const ctx = chosen
    .map((s) => `[${Math.round((s.start_ms || 0) / 1000)}s] ${s.text}`)
    .join("\n");

  const system =
    "你是课堂教学评价助手。只依据给出的课堂转写片段回答，不得编造。" +
    "回答用中文，先给结论，再给证据（引用片段并带时间戳）。证据不足时直接说明缺什么。";

  const user =
    `【课堂片段】\n${ctx}\n\n` +
    `【统计】片段数 ${segments.length}，提问次数约 ${metrics.questionCount ?? "-"}\n\n` +
    `【问题】${question}`;

  const res = await fetch(API, {
    method: "POST",
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      model: MODEL,
      messages: [
        { role: "system", content: system },
        { role: "user", content: user },
      ],
      temperature: 0.3,
      max_tokens: 1200,
    }),
  });
  if (!res.ok) throw new Error(`模型 HTTP ${res.status}: ${(await res.text()).slice(0, 160)}`);
  const body = await res.json();
  return {
    answer: body?.choices?.[0]?.message?.content ?? "",
    usedSegments: chosen.length,
    tokens: body?.usage?.total_tokens ?? 0,
  };
}
