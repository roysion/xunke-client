//! 录制：把「拉流」与「落盘」解耦为可测试的纯逻辑。
//!
//! 关键决策：录制必须**复用播放连接**、以 `-c copy` 转封装，禁止转码与录屏。
//! 45 分钟 1080p 约 0.7–1.4 GB，CPU 占用可忽略。

/// 录制来源：平台返回的 flv/hls 地址。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamKind {
    Flv,
    Hls,
}

#[derive(Debug, Clone)]
pub struct RecordPlan {
    /// 拉流地址（含鉴权 token/签名，**不得写入日志**）。
    pub input_url: String,
    /// 目标文件，建议先写 `.part` 再原子重命名。
    pub output_path: String,
    pub kind: StreamKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecordState {
    Idle,
    Connecting,
    Recording,
    Reconnecting,
    Finalizing,
    Done,
    Failed,
}

impl RecordState {
    pub fn can_start(self) -> bool {
        matches!(self, RecordState::Idle | RecordState::Done | RecordState::Failed)
    }
}

/// 生成 ffmpeg 参数（不含程序名）。
///
/// `-fflags +genpts` 修复断流续接后的 PTS 跳变，`-copyts` 保持原始时间戳，
/// 这两项是"断流后文件仍可播"的关键。
pub fn ffmpeg_args(plan: &RecordPlan) -> Vec<String> {
    let fmt = match plan.kind {
        StreamKind::Flv => "flv",
        StreamKind::Hls => "hls",
    };
    vec![
        "-hide_banner".into(),
        "-loglevel".into(),
        "warning".into(),
        "-fflags".into(),
        "+genpts+discardcorrupt".into(),
        "-copyts".into(),
        "-f".into(),
        fmt.into(),
        "-i".into(),
        plan.input_url.clone(),
        "-c".into(),
        "copy".into(),
        "-movflags".into(),
        "+faststart".into(),
        "-y".into(),
        plan.output_path.clone(),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flv_record_is_copy_only() {
        let plan = RecordPlan {
            input_url: "http://example.invalid/live.flv?token=secret".into(),
            output_path: "/tmp/lesson.part.mp4".into(),
            kind: StreamKind::Flv,
        };
        let args = ffmpeg_args(&plan);
        assert!(args.contains(&"-c".to_string()));
        assert!(args.contains(&"copy".to_string()));
        assert!(!args.contains(&"libx264".to_string()));
        assert_eq!(args.iter().filter(|a| *a == "-i").count(), 1);
        let i = args.iter().position(|a| a == "-f").expect("应含 -f");
        assert_eq!(args[i + 1], "flv");
        assert_eq!(args[i + 2], "-i");
        assert_eq!(args[i + 3], plan.input_url);
    }

    #[test]
    fn hls_uses_hls_demuxer() {
        let plan = RecordPlan {
            input_url: "http://example.invalid/live.m3u8".into(),
            output_path: "/tmp/lesson.part.mp4".into(),
            kind: StreamKind::Hls,
        };
        let args = ffmpeg_args(&plan);
        let i = args.iter().position(|a| a == "-f").expect("应含 -f");
        assert_eq!(args[i + 1], "hls");
    }

    #[test]
    fn state_guard_prevents_double_start() {
        assert!(!RecordState::Recording.can_start());
        assert!(!RecordState::Reconnecting.can_start());
        assert!(RecordState::Done.can_start());
    }
}
