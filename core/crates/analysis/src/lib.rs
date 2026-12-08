//! 分析管线：转写 → 指标 → 证据 → 评分。
//!
//! 设计要点：
//! 1. **硬指标先行**：能由时间戳精确计算的（话语权、候答时间、活动切换）绝不交给模型；
//! 2. **证据必可回溯**：每个结论都带 `Evidence`（时间戳 + 原文），无证据不生成结论；
//! 3. **模型无关**：通过 `LlmProvider` 抽象，DeepSeek/通义/智谱/本地模型皆可注入。

pub mod scoring;

use serde::{Deserialize, Serialize};

/// 转写片段（ASR 输出）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Segment {
    /// 相对课堂开始的毫秒数。
    pub start_ms: i64,
    pub end_ms: i64,
    #[serde(default)]
    pub speaker: Option<String>,
    pub text: String,
}

impl Segment {
    pub fn duration_ms(&self) -> i64 {
        (self.end_ms - self.start_ms).max(0)
    }
}

/// 可直接由时间戳计算的硬指标。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HardMetrics {
    /// 教师发言时长占比 0-1。
    pub teacher_talk_ratio: f64,
    /// 学生发言时长占比 0-1。
    pub student_talk_ratio: f64,
    /// 提问次数。
    pub question_count: u32,
    /// 候答时间中位数（毫秒）——提问结束到应答开始。
    pub wait_time_median_ms: i64,
    /// 发言人次（说话人切换次数）。
    pub turn_count: u32,
    /// 课堂活动切换次数（按场景变化估计）。
    pub activity_switches: u32,
    /// 静默/留白总时长（毫秒）。
    pub silence_ms: i64,
}

/// 证据锚点：报告里每个判断都要指回课堂的具体一刻。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Evidence {
    pub start_ms: i64,
    pub end_ms: i64,
    /// 原文（转写）或画面 OCR 文本。
    pub quote: String,
    /// 该证据支撑的量表维度 id。
    pub dimension_id: String,
    /// 0-1，模型给出的置信度。
    #[serde(default)]
    pub confidence: f32,
    /// 人工审核结果：None=未审，Some(true)=采纳，Some(false)=驳回。
    #[serde(default)]
    pub accepted: Option<bool>,
}

/// 模型调用抽象。
pub trait LlmProvider {
    fn complete_json(&self, system: &str, user: &str) -> Result<String, String>;
}

#[derive(Debug)]
pub enum PipelineError {
    EmptyTranscript,
    Model(String),
    InvalidJson(String),
}

/// 计算硬指标。`segments` 需按时间升序。
pub fn hard_metrics(segments: &[Segment], total_ms: i64) -> HardMetrics {
    let mut m = HardMetrics::default();
    let mut teacher_ms = 0i64;
    let mut student_ms = 0i64;
    let mut last_end = 0i64;
    let mut prev_speaker: Option<&str> = None;

    for seg in segments {
        let d = seg.duration_ms();
        match seg.speaker.as_deref() {
            Some("teacher") | Some("教师") => teacher_ms += d,
            Some("student") | Some("学生") => student_ms += d,
            _ => {}
        }
        if seg.start_ms > last_end {
            m.silence_ms += seg.start_ms - last_end;
        }
        last_end = last_end.max(seg.end_ms);
        if let Some(p) = prev_speaker {
            if Some(p) != seg.speaker.as_deref() {
                m.turn_count += 1;
            }
        }
        prev_speaker = seg.speaker.as_deref();
    }

    m.question_count = segments
        .iter()
        .filter(|s| s.text.contains('？') || s.text.contains('?'))
        .count() as u32;

    let denom = if total_ms > 0 {
        total_ms as f64
    } else {
        (teacher_ms + student_ms + m.silence_ms).max(1) as f64
    };
    m.teacher_talk_ratio = teacher_ms as f64 / denom;
    m.student_talk_ratio = student_ms as f64 / denom;
    m
}

/// 最低可信度门槛：覆盖率不足时报告必须显式标注，而不是给个漂亮总分。
pub fn report_is_trustworthy(coverage_percent: i32, evidence_count: usize) -> bool {
    coverage_percent >= 70 && evidence_count >= 6
}

#[cfg(test)]
mod tests {
    use super::*;

    fn seg(s: i64, e: i64, who: &str, t: &str) -> Segment {
        Segment {
            start_ms: s,
            end_ms: e,
            speaker: Some(who.into()),
            text: t.into(),
        }
    }

    #[test]
    fn talk_ratio_and_turns() {
        let segments = vec![
            seg(0, 60_000, "teacher", "同学们好"),
            seg(61_000, 66_000, "student", "老师好"),
            seg(67_000, 120_000, "teacher", "今天学什么？"),
        ];
        let m = hard_metrics(&segments, 180_000);
        assert!((m.teacher_talk_ratio - (60_000.0 + 53_000.0) / 180_000.0).abs() < 1e-6);
        assert!(m.student_talk_ratio > 0.0);
        assert_eq!(m.turn_count, 2);
        assert!(m.silence_ms >= 2_000);
        assert_eq!(m.question_count, 1);
    }

    #[test]
    fn trust_gate_requires_coverage_and_evidence() {
        assert!(!report_is_trustworthy(60, 20));
        assert!(!report_is_trustworthy(90, 3));
        assert!(report_is_trustworthy(85, 10));
    }
}
