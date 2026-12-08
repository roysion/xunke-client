import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// 播放器封装（libmpv 内核）。
///
/// 选 media_kit 的原因：同一个内核在 Windows/Android/iOS/Linux 上都能解
/// HLS（含 AES-128）与 FLV，避免 ExoPlayer + AVPlayer 两套实现。
class PlayerView extends StatefulWidget {
  const PlayerView({super.key, required this.url, this.autoplay = true});

  final String url;
  final bool autoplay;

  @override
  State<PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends State<PlayerView> {
  late final Player _player;
  late final VideoController _controller;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    _player.stream.error.listen((e) {
      debugPrint('播放错误: $e');
    });
    _player.open(Media(widget.url), play: widget.autoplay);
  }

  @override
  void didUpdateWidget(covariant PlayerView old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _player.open(Media(widget.url), play: widget.autoplay);
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  /// 供外部（录制）复用同一条播放连接。
  Player get player => _player;

  @override
  Widget build(BuildContext context) {
    return Video(
      controller: _controller,
      controls: AdaptiveVideoControls,
      fit: BoxFit.contain,
    );
  }
}
