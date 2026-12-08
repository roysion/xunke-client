//! 评分 CLI：把 Rust 评分引擎暴露给 BFF（Node）调用。
//!
//! 两个子命令，一次调用只做一件事，避免把 LLM 调用耦合进核心库：
//!
//! ```text
//! xunke-score prompts   --rubric r.json --transcript t.json
//!     → [{dimension_id, name, weight, prompt}]
//!
//! xunke-score aggregate --rubric r.json --transcript t.json --drafts d.json
//!     → {metrics, dimensions[], total, coverage, level}
//! ```
//!
//! 设计动机：LLM 编排（重试、限流、密钥）留在 BFF；打分口径（判据、硬指标、
//! 证据回锚、加权与覆盖率）留在 Rust，四端与 BFF 共用同一套口径。

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::process::ExitCode;

use serde::{Deserialize, Serialize};

use xunke_analysis::scoring::{self, DimensionDraft};
use xunke_analysis::{hard_metrics, HardMetrics, Segment};
use xunke_rubric::{DimensionScore, Rubric};

#[derive(Debug, Deserialize)]
struct Transcript {
    #[serde(default)]
    meta: Meta,
    #[serde(default)]
    segments: Vec<Segment>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Meta {
    #[serde(default)]
    duration_ms: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct PromptItem {
    dimension_id: String,
    name: String,
    weight: i32,
    prompt: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct DimensionOut {
    dimension_id: String,
    name: String,
    weight: i32,
    score: Option<f64>,
    confidence: f32,
    rationale: String,
    suggestions: Vec<String>,
    evidence: Vec<EvidenceOut>,
    hit_rate: u32,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct EvidenceOut {
    start_ms: i64,
    end_ms: i64,
    quote: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct AggregateOut {
    rubric_id: String,
    metrics: HardMetrics,
    dimensions: Vec<DimensionOut>,
    total: Option<f64>,
    coverage: i32,
    level: Option<LevelOut>,
}

#[derive(Debug, Serialize)]
struct LevelOut {
    code: String,
    label: String,
}

fn die(msg: impl std::fmt::Display) -> ExitCode {
    eprintln!("{msg}");
    ExitCode::from(2)
}

fn arg<'a>(args: &'a [String], name: &str) -> Option<&'a str> {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1))
        .map(|s| s.as_str())
}

fn load_rubric(path: &str) -> Result<Rubric, String> {
    let raw = fs::read_to_string(path).map_err(|e| format!("读取量表失败: {e}"))?;
    Rubric::from_json(&raw).map_err(|e| e.to_string())
}

fn load_transcript(path: &str) -> Result<Transcript, String> {
    let raw = fs::read_to_string(path).map_err(|e| format!("读取转写失败: {e}"))?;
    serde_json::from_str(&raw).map_err(|e| format!("转写 JSON 解析失败: {e}"))
}

/// 证据预算：超长转写按等距抽样，保证覆盖全课而不是只喂开头。
fn budget(segments: &[Segment], max_chars: usize) -> Vec<Segment> {
    let total: usize = segments.iter().map(|s| s.text.chars().count()).sum();
    if total <= max_chars || segments.is_empty() {
        return segments.to_vec();
    }
    let keep = (max_chars * segments.len() / total).max(8).min(segments.len());
    let step = (segments.len() / keep).max(1);
    segments.iter().step_by(step).cloned().collect()
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    let cmd = args.get(1).map(|s| s.as_str()).unwrap_or("");

    let (rubric_path, transcript_path) = match (arg(&args, "--rubric"), arg(&args, "--transcript")) {
        (Some(r), Some(t)) => (r, t),
        _ => return die("用法: xunke-score <prompts|aggregate> --rubric <file> --transcript <file> [--drafts <file>]"),
    };

    let rubric = match load_rubric(rubric_path) {
        Ok(r) => r,
        Err(e) => return die(e),
    };
    if let Err(e) = rubric.validate() {
        return die(format!("量表校验失败: {e}"));
    }
    let tr = match load_transcript(transcript_path) {
        Ok(t) => t,
        Err(e) => return die(e),
    };

    let total_ms = if tr.meta.duration_ms > 0 {
        tr.meta.duration_ms
    } else {
        tr.segments.iter().map(|s| s.end_ms).max().unwrap_or(0)
    };

    match cmd {
        "prompts" => {
            let items: Vec<PromptItem> = rubric
                .dimensions
                .iter()
                .map(|d| PromptItem {
                    dimension_id: d.id.clone(),
                    name: d.name.clone(),
                    weight: d.weight,
                    prompt: scoring::build_prompt(d, &budget(&tr.segments, 6000), &hard_metrics(&tr.segments, total_ms)),
                })
                .collect();
            match serde_json::to_string(&items) {
                Ok(s) => {
                    println!("{s}");
                    ExitCode::SUCCESS
                }
                Err(e) => die(e),
            }
        }
        "aggregate" => {
            let drafts_path = match arg(&args, "--drafts") {
                Some(p) => p,
                None => return die("aggregate 需要 --drafts"),
            };
            let raw = match fs::read_to_string(drafts_path) {
                Ok(r) => r,
                Err(e) => return die(format!("读取 drafts 失败: {e}")),
            };
            let drafts: BTreeMap<String, DimensionDraft> = match serde_json::from_str(&raw) {
                Ok(d) => d,
                Err(e) => return die(format!("drafts JSON 解析失败: {e}")),
            };

            let mut outs = Vec::new();
            let mut scores = Vec::new();
            for d in &rubric.dimensions {
                let draft = drafts.get(&d.id).cloned().unwrap_or_default();
                let (evidence, stats) = scoring::reanchor(&draft.evidence, &tr.segments, &d.id);
                // 无有效证据时不承认模型给出的分数——宁可"证据不足"，不给假分。
                let score = if evidence.is_empty() { None } else { draft.score };
                outs.push(DimensionOut {
                    dimension_id: d.id.clone(),
                    name: d.name.clone(),
                    weight: d.weight,
                    score,
                    confidence: draft.confidence,
                    rationale: draft.rationale,
                    suggestions: draft.suggestions,
                    evidence: evidence
                        .iter()
                        .map(|e| EvidenceOut { start_ms: e.start_ms, end_ms: e.end_ms, quote: e.quote.clone() })
                        .collect(),
                    hit_rate: stats.hit_rate(),
                });
                scores.push(DimensionScore {
                    dimension_id: d.id.clone(),
                    score,
                    evidence_refs: evidence.iter().map(|e| e.quote.clone()).collect(),
                    rationale: String::new(),
                });
            }

            let coverage = rubric.coverage(&scores);
            let total = rubric.total(&scores);
            let level = total.and_then(|t| rubric.level_for(t)).map(|l| LevelOut {
                code: l.code.clone(),
                label: l.label.clone(),
            });

            let out = AggregateOut {
                rubric_id: rubric.id.clone(),
                metrics: hard_metrics(&tr.segments, total_ms),
                dimensions: outs,
                total,
                coverage,
                level,
            };
            match serde_json::to_string(&out) {
                Ok(s) => {
                    println!("{s}");
                    ExitCode::SUCCESS
                }
                Err(e) => die(e),
            }
        }
        _ => die(format!("未知子命令: {cmd}")),
    }
}
