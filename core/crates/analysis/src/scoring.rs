//! 评分协议：提示词构造 + 证据回锚。
//!
//! 对应 `docs/05-量表规范.md` §4。三条硬规则：
//! 1. **LLM 的时间戳不可信**——模型会把 577s 标成 1s，必须用 quote 回查原文；
//! 2. **无证据不给分**——回锚失败的证据直接丢弃，宁可少一条；
//! 3. **覆盖率必须与总分同时展示**——见 `xunke_rubric::Rubric::total`。

use serde::{Deserialize, Serialize};

use xunke_rubric::Dimension;

use crate::{Evidence, HardMetrics, Segment};

/// 模型返回的证据（只信 `quote`，时间戳一律重算）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct EvidenceDraft {
    #[serde(default)]
    pub quote: String,
    #[serde(default)]
    pub start_ms: i64,
    #[serde(default)]
    pub end_ms: i64,
}

/// 模型返回的单个维度评分。
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct DimensionDraft {
    #[serde(default)]
    pub score: Option<f64>,
    #[serde(default)]
    pub confidence: f32,
    #[serde(default)]
    pub evidence: Vec<EvidenceDraft>,
    #[serde(default)]
    pub rationale: String,
    #[serde(default)]
    pub suggestions: Vec<String>,
}

/// 回锚结果统计，用于监控提示词质量。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ReanchorStats {
    pub kept: usize,
    pub dropped: usize,
}

impl ReanchorStats {
    /// 回锚命中率（0-100）。低于 80 说明提示词或转写质量有问题。
    pub fn hit_rate(&self) -> u32 {
        let total = self.kept + self.dropped;
        if total == 0 {
            0
        } else {
            (self.kept as u32) * 100 / total as u32
        }
    }
}

/// 把模型给的证据按原文回查到真实片段。
///
/// 匹配顺序：包含 → 前缀（≥10 字）。都失败则丢弃该条证据。
pub fn reanchor(drafts: &[EvidenceDraft], segments: &[Segment], dimension_id: &str) -> (Vec<Evidence>, ReanchorStats) {
    let mut kept = Vec::new();
    let mut dropped = 0usize;

    for d in drafts {
        let q = d.quote.trim().trim_matches(|c| c == '“' || c == '”' || c == '"');
        if q.is_empty() {
            dropped += 1;
            continue;
        }

        let hit = segments
            .iter()
            .find(|s| s.text.contains(q) || (q.len() >= 8 && q.contains(s.text.as_str())))
            .or_else(|| {
                // 退化：公共前缀 ≥ 10 字符
                let mut best: Option<(&Segment, usize)> = None;
                for s in segments {
                    let n = q
                        .chars()
                        .zip(s.text.chars())
                        .take_while(|(a, b)| a == b)
                        .count();
                    if n >= 10 && best.map_or(true, |(_, bn)| n > bn) {
                        best = Some((s, n));
                    }
                }
                best.map(|(s, _)| s)
            });

        match hit {
            Some(s) => kept.push(Evidence {
                start_ms: s.start_ms,
                end_ms: s.end_ms,
                quote: s.text.clone(),
                dimension_id: dimension_id.to_string(),
                confidence: 0.0,
                accepted: None,
            }),
            None => dropped += 1,
        }
    }

    let stats = ReanchorStats { kept: kept.len(), dropped };
    (kept, stats)
}

/// 构造单维度评分提示词。
///
/// 只投喂与维度相关的证据片段；长转写由调用方先做召回。
pub fn build_prompt(dim: &Dimension, segments: &[Segment], metrics: &HardMetrics) -> String {
    let mut s = String::with_capacity(2048);
    s.push_str(&format!(
        "【评价维度】{}（权重 {}%）\n【维度定位】{}\n\n【二级指标（判据）】\n",
        dim.name, dim.weight, dim.positioning
    ));
    for d in &dim.descriptors {
        s.push_str(d);
        s.push('\n');
    }
    s.push_str("\n【观察点】\n");
    s.push_str(&dim.observation_points.join("、"));
    s.push_str(&format!(
        "\n\n【本课硬指标】教师话语 {:.0}% / 学生话语 {:.0}% / 提问 {} 次 / 发言轮次 {} / 留白 {}s\n",
        metrics.teacher_talk_ratio * 100.0,
        metrics.student_talk_ratio * 100.0,
        metrics.question_count,
        metrics.turn_count,
        metrics.silence_ms / 1000
    ));
    s.push_str("\n【转写证据片段】\n");
    for seg in segments {
        s.push_str(&format!(
            "[{:.0}s] {}：{}\n",
            seg.start_ms as f64 / 1000.0,
            match seg.speaker.as_deref() {
                Some("teacher") | Some("教师") => "教师",
                Some("student") | Some("学生") => "学生",
                _ => "未知",
            },
            seg.text
        ));
    }
    s.push_str(
        "\n请依据上述判据给该维度打分。只评价本维度；每条证据的 quote 必须来自上面片段原文；\
         片段不足以判断时 score 必须为 null，并说明缺什么证据。",
    );
    s.push_str(if dim.prompts.common_mistakes.is_empty() {
        ""
    } else {
        "\n【常见误判】\n"
    });
    if !dim.prompts.common_mistakes.is_empty() {
        s.push_str(&dim.prompts.common_mistakes);
    }
    s
}

/// 模型回包的 JSON 提取：容忍 ```json 围栏与前后杂字符。
pub fn extract_json(text: &str) -> Result<DimensionDraft, String> {
    let start = text.find('{').ok_or_else(|| "响应中无 JSON".to_string())?;
    let end = text.rfind('}').ok_or_else(|| "响应 JSON 不完整".to_string())?;
    if end <= start {
        return Err("响应 JSON 顺序异常".into());
    }
    serde_json::from_str(&text[start..=end]).map_err(|e| format!("JSON 解析失败: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use xunke_rubric::Rubric;

    const LIUWEI: &str = include_str!("../../../../docs/rubric/liuwei-v1.json");

    fn seg(s: i64, e: i64, who: &str, t: &str) -> Segment {
        Segment {
            start_ms: s,
            end_ms: e,
            speaker: Some(who.into()),
            text: t.into(),
        }
    }

    fn dim(id: &str) -> Dimension {
        Rubric::from_json(LIUWEI).unwrap().dimension(id).unwrap().clone()
    }

    #[test]
    fn reanchor_uses_real_timestamp_not_model_guess() {
        let segments = vec![
            seg(0, 45_000, "teacher", "同学们好，上节课我们认识了三角形"),
            seg(577_000, 640_000, "teacher", "为什么会有误差？想一想量角器准不准"),
        ];
        // 模型把 577s 写成了 1s
        let drafts = vec![EvidenceDraft {
            quote: "为什么会有误差？".into(),
            start_ms: 1_000,
            end_ms: 2_000,
        }];
        let (ev, st) = reanchor(&drafts, &segments, "d4");
        assert_eq!(st.kept, 1);
        assert_eq!(st.dropped, 0);
        assert_eq!(ev[0].start_ms, 577_000, "必须用原文片段的真实时间");
        assert_eq!(ev[0].end_ms, 640_000);
        assert_eq!(ev[0].dimension_id, "d4");
    }

    #[test]
    fn reanchor_drops_unmatched_evidence() {
        let segments = vec![seg(0, 1000, "teacher", "这节课我们学习三角形")];
        let drafts = vec![
            EvidenceDraft { quote: "完全不存在的句子".into(), ..Default::default() },
            EvidenceDraft { quote: "".into(), ..Default::default() },
        ];
        let (ev, st) = reanchor(&drafts, &segments, "d1");
        assert!(ev.is_empty());
        assert_eq!(st.dropped, 2);
        assert_eq!(st.hit_rate(), 0);
    }

    #[test]
    fn reanchor_handles_prefix_variant() {
        let segments = vec![seg(60_000, 95_000, "teacher", "今天我们要研究三角形的一个秘密，先请大家量一量内角")];
        // 模型改写了个别字，但前 10 字一致
        let drafts = vec![EvidenceDraft {
            quote: "今天我们要研究三角形的一个秘密，先请大家动手量内角".into(),
            ..Default::default()
        }];
        let (ev, st) = reanchor(&drafts, &segments, "d2");
        assert_eq!(st.kept, 1);
        assert_eq!(ev[0].start_ms, 60_000);
    }

    #[test]
    fn prompt_contains_rubric_and_metrics() {
        let d = dim("d4");
        let segments = vec![seg(0, 1000, "teacher", "为什么会有误差？")];
        let metrics = HardMetrics {
            teacher_talk_ratio: 0.3,
            student_talk_ratio: 0.57,
            question_count: 10,
            turn_count: 20,
            ..Default::default()
        };
        let p = build_prompt(&d, &segments, &metrics);
        assert!(p.contains("思维品质"));
        assert!(p.contains("权重 20%"));
        assert!(p.contains("为什么会有误差？"));
        assert!(p.contains("教师话语 30%"));
        assert!(p.contains("score 必须为 null"));
    }

    #[test]
    fn extract_json_survives_fences() {
        let raw = "好的，以下是结果：\n```json\n{\"score\": 82, \"confidence\": 0.72, \"rationale\": \"ok\"}\n```";
        let d = extract_json(raw).unwrap();
        assert_eq!(d.score, Some(82.0));
        assert!((d.confidence - 0.72).abs() < 1e-6);
    }

    #[test]
    fn extract_json_rejects_garbage() {
        assert!(extract_json("没有 JSON").is_err());
    }
}
