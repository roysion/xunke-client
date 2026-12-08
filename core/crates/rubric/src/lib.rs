//! 量表引擎：结构定义、校验、加权计分、等级判定。
//!
//! 量表来源可以是平台「证据评价模板」，也可以是用户上传的 Excel/Word 解析结果。
//! 本 crate 只关心**规范化后的 JSON**，不关心解析（解析属导入层）。

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Rubric {
    pub schema_version: String,
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub version: Option<String>,
    pub scoring: Scoring,
    pub dimensions: Vec<Dimension>,
    #[serde(default)]
    pub open_ended: Vec<OpenQuestion>,
    #[serde(default)]
    pub meta: Meta,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Scoring {
    pub method: String,
    pub dimension_scale: Scale,
    pub total_scale: Scale,
    #[serde(default)]
    pub allow_half: bool,
    #[serde(default)]
    pub levels: Vec<Level>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Scale {
    pub min: i32,
    pub max: i32,
    #[serde(default)]
    pub step: Option<i32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Level {
    pub code: String,
    pub label: String,
    pub min: i32,
    pub max: i32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Dimension {
    pub id: String,
    #[serde(default)]
    pub order: i32,
    pub code: String,
    pub name: String,
    /// 权重，全部维度之和应为 100。
    pub weight: i32,
    #[serde(default)]
    pub positioning: String,
    #[serde(default)]
    pub descriptors: Vec<String>,
    #[serde(default)]
    pub observation_points: Vec<String>,
    #[serde(default)]
    pub evidence: Evidence,
    #[serde(default)]
    pub prompts: Prompts,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Evidence {
    #[serde(default)]
    pub primary: Vec<String>,
    #[serde(default)]
    pub supporting: Vec<String>,
    #[serde(default)]
    pub auto_indicators: Vec<String>,
    #[serde(default)]
    pub note: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Prompts {
    #[serde(default)]
    pub focus: String,
    #[serde(default)]
    pub common_mistakes: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OpenQuestion {
    pub id: String,
    pub label: String,
    #[serde(default)]
    pub required: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Meta {
    #[serde(default)]
    pub total_weight: Option<i32>,
}

/// 单个维度的评分结果。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DimensionScore {
    pub dimension_id: String,
    /// 0-100；`None` 表示证据不足、不应臆断给分。
    pub score: Option<f64>,
    #[serde(default)]
    pub evidence_refs: Vec<String>,
    #[serde(default)]
    pub rationale: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RubricResult {
    pub rubric_id: String,
    pub total: Option<f64>,
    pub level: Option<String>,
    pub dimensions: Vec<DimensionScore>,
}

#[derive(Debug)]
pub enum RubricError {
    Json(serde_json::Error),
    WeightSum(i32),
    UnknownDimension(String),
    DuplicateDimension(String),
}

impl core::fmt::Display for RubricError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            RubricError::Json(e) => write!(f, "量表 JSON 解析失败: {e}"),
            RubricError::WeightSum(s) => write!(f, "权重之和应为 100，实际 {s}"),
            RubricError::UnknownDimension(id) => write!(f, "未知维度: {id}"),
            RubricError::DuplicateDimension(id) => write!(f, "维度重复: {id}"),
        }
    }
}

impl std::error::Error for RubricError {}

impl Rubric {
    pub fn from_json(s: &str) -> Result<Self, RubricError> {
        serde_json::from_str(s).map_err(RubricError::Json)
    }

    pub fn weight_sum(&self) -> i32 {
        self.dimensions.iter().map(|d| d.weight).sum()
    }

    /// 结构自检：权重和为 100、维度不重复。
    pub fn validate(&self) -> Result<(), RubricError> {
        let sum = self.weight_sum();
        if sum != 100 {
            return Err(RubricError::WeightSum(sum));
        }
        let mut seen = std::collections::HashSet::new();
        for d in &self.dimensions {
            if !seen.insert(d.id.as_str()) {
                return Err(RubricError::DuplicateDimension(d.id.clone()));
            }
        }
        Ok(())
    }

    pub fn dimension(&self, id: &str) -> Result<&Dimension, RubricError> {
        self.dimensions
            .iter()
            .find(|d| d.id == id)
            .ok_or_else(|| RubricError::UnknownDimension(id.to_string()))
    }

    /// 加权总分（按**已覆盖权重**归一化）。
    ///
    /// 不能除以总权重 100：缺失维度只进分母不进分子会系统性压低总分
    /// （实测同一节课 45% 覆盖率下算出 33 分，归一化后是 80 分，结论相反）。
    /// 覆盖率由 `coverage()` 单独返回，报告必须同时展示二者。
    pub fn total(&self, scores: &[DimensionScore]) -> Option<f64> {
        let mut acc = 0.0f64;
        let mut weights = 0i32;
        for s in scores {
            let d = self.dimensions.iter().find(|d| d.id == s.dimension_id)?;
            // 只有真正给了分的维度才进分子与分母；全为 None 时必须返回 None，
            // 否则会得出"0 分 / 待改进"这种完全错误的结论。
            if let Some(v) = s.score {
                weights += d.weight;
                acc += v * d.weight as f64;
            }
        }
        if weights == 0 {
            return None;
        }
        Some(acc / weights as f64)
    }

    /// 已评分维度覆盖的权重占比（0-100），用于判断结论可信度。
    pub fn coverage(&self, scores: &[DimensionScore]) -> i32 {
        let scored: i32 = scores
            .iter()
            .filter(|s| s.score.is_some())
            .filter_map(|s| self.dimensions.iter().find(|d| d.id == s.dimension_id))
            .map(|d| d.weight)
            .sum();
        let denom: i32 = self.dimensions.iter().map(|d| d.weight).sum();
        if denom == 0 {
            0
        } else {
            scored * 100 / denom
        }
    }

    pub fn level_for(&self, total: f64) -> Option<&Level> {
        self.scoring
            .levels
            .iter()
            .find(|l| total >= l.min as f64 && total <= l.max as f64 + f64::EPSILON)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIUWEI: &str = include_str!("../../../../docs/rubric/liuwei-v1.json");

    fn sample() -> Rubric {
        Rubric::from_json(LIUWEI).expect("内置六维量表应可解析")
    }

    #[test]
    fn parses_six_dimensions() {
        let r = sample();
        assert_eq!(r.dimensions.len(), 6);
        assert_eq!(r.weight_sum(), 100);
        r.validate().unwrap();
    }

    #[test]
    fn dimensions_carry_evidence_plan() {
        let r = sample();
        let d = r.dimension("d4").unwrap();
        assert_eq!(d.name, "思维品质");
        assert!(d.evidence.auto_indicators.iter().any(|i| i == "wait_time_distribution"));
    }

    #[test]
    fn weighted_total_is_correct() {
        let r = sample();
        let scores: Vec<DimensionScore> = r
            .dimensions
            .iter()
            .map(|d| DimensionScore {
                dimension_id: d.id.clone(),
                score: Some(90.0),
                evidence_refs: vec![],
                rationale: String::new(),
            })
            .collect();
        let total = r.total(&scores).unwrap();
        assert!((total - 90.0).abs() < 1e-9);
        assert_eq!(r.level_for(total).unwrap().label, "优秀");
        assert_eq!(r.coverage(&scores), 100);
    }

    #[test]
    fn partial_coverage_normalizes_instead_of_deflating() {
        // d2 权重 30、得分 80；若按 /100 会得 24 分（误导），归一化后应仍是 80
        let r = sample();
        let scores = vec![DimensionScore {
            dimension_id: "d2".into(),
            score: Some(80.0),
            evidence_refs: vec![],
            rationale: String::new(),
        }];
        assert!((r.total(&scores).unwrap() - 80.0).abs() < 1e-9);
        assert_eq!(r.coverage(&scores), 30);
    }

    #[test]
    fn all_dimensions_none_yields_no_total() {
        let r = sample();
        let scores: Vec<DimensionScore> = r
            .dimensions
            .iter()
            .map(|d| DimensionScore {
                dimension_id: d.id.clone(),
                score: None,
                evidence_refs: vec![],
                rationale: "证据不足".into(),
            })
            .collect();
        assert!(r.total(&scores).is_none(), "全维度无证据时不能给出 0 分");
        assert_eq!(r.coverage(&scores), 0);
    }

    #[test]
    fn missing_dimension_lowers_coverage() {
        let r = sample();
        let scores = vec![DimensionScore {
            dimension_id: "d2".into(),
            score: Some(80.0),
            evidence_refs: vec![],
            rationale: String::new(),
        }];
        assert_eq!(r.coverage(&scores), 30);
    }

    #[test]
    fn rejects_bad_weight_sum() {
        let mut r = sample();
        r.dimensions[0].weight = 20;
        assert!(matches!(r.validate(), Err(RubricError::WeightSum(_))));
    }
}
