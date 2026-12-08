//! 登录域：设备指纹、表单构造、口令加密抽象。
//!
//! 平台要求的口令加密为 RSAES-PKCS1-v1_5 + Base64（前端 JSEncrypt 等价实现）。
//! 具体加密由各端以 `PasswordEncryptor` 提供（Rust 端可用 `rsa` crate，
//! iOS/Android 亦可调用系统库），本 crate 不绑定密码学实现。

use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug)]
pub enum AuthError {
    Encrypt(String),
    MalformedKey(String),
}

impl core::fmt::Display for AuthError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            AuthError::Encrypt(m) => write!(f, "口令加密失败: {m}"),
            AuthError::MalformedKey(m) => write!(f, "公钥格式异常: {m}"),
        }
    }
}

impl std::error::Error for AuthError {}

/// 设备指纹生成器。
///
/// 平台以 `guestId` 识别设备、配合 `X-Device-Token` 记忆可信设备，
/// 因此**必须持久化**：同一设备重装后视为新设备，会触发二次校验。
pub fn new_guest_id(seed: u64) -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0);
    let mut x = seed ^ nanos ^ ((std::process::id() as u64) << 32);
    let mut out = String::with_capacity(32);
    while out.len() < 32 {
        // xorshift64*
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        let v = x.wrapping_mul(0x2545_F491_4F6C_DD1D);
        out.push_str(&format!("{:016x}", v));
    }
    out.truncate(32);
    out
}

/// 口令加密能力，由平台实现方注入。
pub trait PasswordEncryptor {
    fn encrypt(&self, public_key_pem: &str, plain: &str) -> Result<String, AuthError>;
}

/// 第一步登录表单（`loginSimpleV2`）。
#[derive(Debug, Clone)]
pub struct LoginStep1<'a> {
    pub login_no: &'a str,
    pub encrypted_password: String,
    pub guest_id: &'a str,
    pub identity: u8,
    pub captcha: &'a str,
    pub captcha_key: &'a str,
}

impl<'a> LoginStep1<'a> {
    pub fn to_form(&self) -> Vec<(&'static str, String)> {
        vec![
            ("loginNo", self.login_no.to_string()),
            ("password", self.encrypted_password.clone()),
            ("guestId", self.guest_id.to_string()),
            ("type", self.identity.to_string()),
            ("captcha", self.captcha.to_string()),
            ("captchaKey", self.captcha_key.to_string()),
        ]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guest_id_is_32_hex_chars() {
        let g = new_guest_id(42);
        assert_eq!(g.len(), 32);
        assert!(g.chars().all(|c| c.is_ascii_hexdigit()));
    }

    #[test]
    fn guest_id_is_stable_for_same_inputs_at_least_in_format() {
        assert_eq!(new_guest_id(1).len(), new_guest_id(1).len());
    }

    #[test]
    fn login_form_keeps_expected_fields() {
        let f = LoginStep1 {
            login_no: "151****0321",
            encrypted_password: "BASE64".into(),
            guest_id: "deadbeef",
            identity: 1,
            captcha: "AB12",
            captcha_key: "1700000000000",
        };
        let form = f.to_form();
        let keys: Vec<_> = form.iter().map(|(k, _)| *k).collect();
        assert_eq!(keys, ["loginNo", "password", "guestId", "type", "captcha", "captchaKey"]);
    }
}
