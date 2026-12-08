//! 平台 REST 客户端：只放类型与端点常量。
//!
//! 设计原则：不做 IO。传输层（reqwest / 系统网络栈）由上层注入，
//! 这样既能在纯单测里验证契约，也能在四端各自替换实现。

use serde::Deserialize;

/// 平台统一响应封装：`{code, data, message, query, success, sysTime}`。
///
/// `code` 在不同接口下可能是字符串（"500"）、数字或 null，故按 `Value` 保留原样，
/// 由调用方按需解释，避免类型假设导致反序列化失败。
#[derive(Debug, Clone, Deserialize)]
pub struct ApiEnvelope<T> {
    #[serde(default)]
    pub code: serde_json::Value,
    #[serde(default)]
    pub data: Option<T>,
    #[serde(default)]
    pub message: Option<String>,
    #[serde(default)]
    pub success: bool,
}

impl<T> ApiEnvelope<T> {
    /// 业务成功（平台以 `success` 为准，HTTP 恒为 200）。
    pub fn is_ok(&self) -> bool {
        self.success
    }

    /// 业务体，失败时返回错误信息。
    pub fn into_data(self) -> Result<T, ApiError> {
        if self.success {
            self.data
                .ok_or_else(|| ApiError::BadResponse("success=true 但 data 为空".into()))
        } else {
            Err(ApiError::Business {
                code: self.code.to_string(),
                message: self.message.unwrap_or_default(),
            })
        }
    }
}

#[derive(Debug)]
pub enum ApiError {
    Business { code: String, message: String },
    BadResponse(String),
}

impl core::fmt::Display for ApiError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            ApiError::Business { code, message } => write!(f, "业务错误[{code}]: {message}"),
            ApiError::BadResponse(m) => write!(f, "响应异常: {m}"),
        }
    }
}

impl std::error::Error for ApiError {}

/// 平台接口路径（实测提取，勿在日志中打印完整 token）。
pub mod endpoints {
    // ---- 鉴权 ----
    pub const CAPTCHA_IMG: &str = "edu-user/avaWsCaptcha";
    pub const RSA_PUBKEY: &str = "edu-user/my/user/itemKeyForLoginSimpleV2";
    pub const LOGIN_STEP1: &str = "edu-user/my/user/loginSimpleV2";
    pub const LOGIN_STEP2: &str = "edu-user/my/user/loginSimpleV2ForTicket";
    pub const REFRESH_TOKEN: &str = "edu-user/my/user/refreshToken";

    // ---- 巡课 ----
    pub const TOUR_CAMPUS: &str = "edu-live/protect/campus/pageForRegionTour";
    pub const TOUR_BUILDING: &str = "edu-live/protect/building/pageForRegionTour";
    pub const TOUR_FLOOR: &str = "edu-live/protect/floor/pageForRegionTour";
    pub const TOUR_EQUIPMENT: &str = "edu-live/protect/recordEquipment/pageForRegionTour";
    pub const TOUR_LIVE_ITEM: &str = "edu-live/protect/live/itemForRegionTour";
    pub const LIVE_STREAM: &str = "edu-live/protect/live/liveStream";

    // ---- 报告 / 量表 ----
    pub const AI_REPORT: &str = "edu-live/public/chatAiTask/getReport";
    pub const SUBTITLE: &str = "edu-video/public/subtitle/itemByTarget";
    pub const EVAL_TEMPLATES: &str = "edu-live/my/evidenceEvaluationTemplate/listUsedTemplate";
    pub const SUPERVISE_SCORE: &str = "edu-pk/my/superviseTaskItem/editEvaluationResultForArea";
}
