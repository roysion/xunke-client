#!/usr/bin/env python3
"""量表评分引擎原型（PoC）。

输入：量表 JSON + 课堂转写 JSON
输出：逐维度评分 + 加权总分 + 等级 + 证据锚点（Markdown/JSON）

设计要点（对应 docs/05-量表规范.md）：
  1. 硬指标本地算，不经模型；
  2. 分维检索，不把全文塞给模型；
  3. 强制证据引用 + 无证据可给 null；
  4. 覆盖率不足时报告降级。

用法：
  DEEPSEEK_KEY=$(cat .tools/deepseek.key) python3 prototype/score_rubric.py \
      --rubric docs/rubric/liuwei-v1.json \
      --transcript prototype/sample_transcript.json \
      --out prototype/out
"""
import argparse
import json
import os
import sys
import urllib.request

API = "https://api.deepseek.com/chat/completions"
MODEL = os.environ.get("DEEPSEEK_MODEL", "deepseek-chat")

# 维度 → 检索关键词（后续应移入量表 JSON 的 evidence.keywords）
KEYWORDS = {
    "learning_goal": ["目标", "学会", "掌握", "这节课", "今天", "收获", "小结", "任务"],
    "learning_content": ["概念", "知识点", "情境", "例题", "迁移", "联系", "生活", "为什么", "规律"],
    "teaching_strategy": ["小组", "讨论", "操作", "动手", "实践", "巡视", "汇报", "合作", "尝试"],
    "thinking_quality": ["为什么", "想一想", "再想想", "如果", "还有没有", "比较", "区别", "证明", "推理"],
    "digital_literacy": ["屏幕", "课件", "平板", "平台", "投屏", "演示"],
    "classroom_culture": ["很好", "不错", "精彩", "鼓励", "没关系", "再试", "谢谢", "请"],
}


def post(payload, key, timeout=120):
    req = urllib.request.Request(
        API,
        data=json.dumps(payload).encode(),
        headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


def hard_metrics(segs, total_ms):
    teacher = sum(s["end_ms"] - s["start_ms"] for s in segs if (s.get("speaker") or "").startswith("teacher"))
    student = sum(s["end_ms"] - s["start_ms"] for s in segs if (s.get("speaker") or "").startswith("student"))
    q = sum(1 for s in segs if "？" in s["text"] or "?" in s["text"])
    turns = 0
    prev = None
    for s in segs:
        if prev is not None and s.get("speaker") != prev:
            turns += 1
        prev = s.get("speaker")
    return {
        "teacher_talk_ratio": round(teacher / total_ms, 3) if total_ms else 0,
        "student_talk_ratio": round(student / total_ms, 3) if total_ms else 0,
        "question_count": q,
        "turn_count": turns,
    }


def pick_evidence(segs, keywords, limit=12, budget_chars=6000):
    """短转写直接全给；长转写才做关键词检索（真实 45 分钟课堂文本约 1-2 万字）。"""
    if sum(len(s["text"]) for s in segs) <= budget_chars:
        return segs

    scored = []
    for s in segs:
        hit = sum(1 for k in keywords if k in s["text"])
        if hit:
            scored.append((hit, s))
    scored.sort(key=lambda x: -x[0])
    chosen = [s for _, s in scored[:limit]]
    chosen.sort(key=lambda s: s["start_ms"])
    return chosen


def fmt_segments(segs, total_ms):
    out = []
    for s in segs:
        t0 = s["start_ms"] / 1000
        who = "教师" if (s.get("speaker") or "").startswith("teacher") else "学生"
        out.append(f"[{t0:.0f}s] {who}：{s['text']}")
    return "\n".join(out)


SYSTEM = (
    "你是严谨的课堂教学评价专家。你只根据给定的转写证据评分，不得臆断。"
    "必须输出 JSON，字段：score(0-100 的整数，或 null), confidence(0-1 的小数), "
    "evidence(数组，每项 {start_ms:int, end_ms:int, quote:string}，quote 必须是转写原文片段), "
    "rationale(string，说明打分依据), suggestions(字符串数组，面向教师的改进建议)。"
    "若证据不足以判断，score 必须为 null，并在 rationale 说明缺什么证据。"
)


def reanchor(evidence, segs):
    """把模型给的证据锚点按原文回查到真实片段。

    模型的时间戳不可信（实测会把 577s 写成 1s），必须用 quote 反查转写原文，
    命中后用真实 start_ms/end_ms；未命中的证据直接丢弃——宁缺毋滥。
    """
    fixed, dropped = [], 0
    for e in evidence:
        q = (e.get("quote") or "").strip().strip("“”\"")
        if not q:
            dropped += 1
            continue
        hit = next((s for s in segs if q in s["text"] or s["text"] in q and len(s["text"]) >= 8), None)
        if hit is None:
            # 退化匹配：取最长公共前缀较长者
            hit = None
            best = 0
            for s in segs:
                n = 0
                for a, b in zip(q, s["text"]):
                    if a != b:
                        break
                    n += 1
                if n > best and n >= 10:
                    best, hit = n, s
        if hit is None:
            dropped += 1
            continue
        fixed.append({
            "start_ms": hit["start_ms"],
            "end_ms": hit["end_ms"],
            "quote": hit["text"],
            "dimension_id": None,
        })
    return fixed, dropped


def score_dimension(dim, segs, metrics, key, total_ms):
    ev = pick_evidence(segs, KEYWORDS.get(dim["code"], [])) or segs[:8]
    user = f"""【评价维度】{dim['name']}（权重 {dim['weight']}%）
【维度定位】{dim['positioning']}

【二级指标（判据）】
{chr(10).join(dim['descriptors'])}

【观察点】
{'、'.join(dim['observationPoints'])}

【本课硬指标】{json.dumps(metrics, ensure_ascii=False)}

【转写证据片段】
{fmt_segments(ev, total_ms)}

请依据上述判据给该维度打分。注意：
- 只评价本维度，不评价其他维度；
- 每条证据的 quote 必须来自上面片段原文；
- 若片段不足以支撑判断，输出 score=null。"""

    payload = {
        "model": MODEL,
        "messages": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": user}],
        "temperature": 0.2,
        "response_format": {"type": "json_object"},
        "max_tokens": 1200,
    }
    resp = post(payload, key)
    txt = resp["choices"][0]["message"]["content"]
    data = json.loads(txt)
    data.setdefault("score", None)
    data.setdefault("confidence", 0.0)
    data.setdefault("evidence", [])
    data.setdefault("rationale", "")
    data.setdefault("suggestions", [])
    return data


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rubric", required=True)
    ap.add_argument("--transcript", required=True)
    ap.add_argument("--out", default="prototype/out")
    args = ap.parse_args()

    key = os.environ.get("DEEPSEEK_KEY")
    if not key:
        sys.exit("缺少 DEEPSEEK_KEY 环境变量")

    rubric = json.load(open(args.rubric, encoding="utf-8"))
    tr = json.load(open(args.transcript, encoding="utf-8"))
    segs = tr["segments"]
    total_ms = tr["meta"]["durationMs"]
    metrics = hard_metrics(segs, total_ms)

    results = []
    for dim in rubric["dimensions"]:
        print(f"→ 评分中：{dim['name']}", file=sys.stderr)
        r = score_dimension(dim, segs, metrics, key, total_ms)
        r["evidence"], dropped = reanchor(r.get("evidence") or [], segs)
        if dropped:
            print(f"   · 丢弃 {dropped} 条无法回锚的证据", file=sys.stderr)
        r["dimension_id"] = dim["id"]
        r["name"] = dim["name"]
        r["weight"] = dim["weight"]
        results.append(r)

    scored = [r for r in results if isinstance(r.get("score"), (int, float))]
    acc = sum(r["score"] * r["weight"] for r in scored)
    coverage = sum(r["weight"] for r in scored)
    # 覆盖不足时不能拿「/100」当总分——那会系统性压低；应按已覆盖权重归一化。
    total = acc / coverage if coverage else None
    raw = acc / 100 if coverage else None
    level = None
    if total is not None:
        for lv in rubric["scoring"]["levels"]:
            if lv["min"] <= total <= lv["max"] + 1e-9:
                level = lv
                break

    out = {
        "rubric": rubric["id"],
        "metrics": metrics,
        "dimensions": results,
        "total": round(total, 2) if total is not None else None,
        "total_raw_over_100": round(raw, 2) if raw is not None else None,
        "coverage": coverage,
        "level": level,
    }
    os.makedirs(args.out, exist_ok=True)
    json.dump(out, open(f"{args.out}/result.json", "w", encoding="utf-8"), ensure_ascii=False, indent=2)

    lines = [f"# 课堂评价报告（{tr['meta']['title']}）", ""]
    lines.append(f"- 量表：{rubric['name']}（{rubric['id']}）")
    lines.append(f"- 时长：{total_ms/60000:.0f} 分钟")
    lines.append(
        f"- 硬指标：教师话语 {metrics['teacher_talk_ratio']*100:.0f}% / "
        f"学生话语 {metrics['student_talk_ratio']*100:.0f}% / "
        f"提问 {metrics['question_count']} 次 / 发言轮次 {metrics['turn_count']}"
    )
    lines.append("")
    if total is None:
        lines.append("> **证据不足，无法给出总分。**")
    else:
        flag = "" if coverage == 100 else f"（证据覆盖率 {coverage}%，已按覆盖权重归一；折算百分制约 {raw:.1f}）"
        lines.append(f"## 总分 {total:.1f}（{level['label'] if level else '—'}）{flag}")
    lines.append("")
    for r in results:
        s = f"{r['score']}" if isinstance(r.get("score"), (int, float)) else "证据不足"
        lines.append(f"### {r['name']}（权重 {r['weight']}%）— {s}")
        lines.append(f"- 置信度：{r.get('confidence')}")
        lines.append(f"- 依据：{r.get('rationale','')}")
        if r.get("evidence"):
            lines.append("- 证据锚点：")
            for e in r["evidence"][:3]:
                lines.append(f"  - [{e.get('start_ms',0)/1000:.0f}s] “{e.get('quote','')}”")
        if r.get("suggestions"):
            lines.append("- 改进建议：")
            for s2 in r["suggestions"][:3]:
                lines.append(f"  - {s2}")
        lines.append("")

    open(f"{args.out}/report.md", "w", encoding="utf-8").write("\n".join(lines))
    print(f"完成：{args.out}/report.md  coverage={coverage}%  total={total}")


if __name__ == "__main__":
    main()
