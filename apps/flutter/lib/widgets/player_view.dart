import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../audio_focus.dart';

/// 播放器封装（libmpv 内核）。
///
/// 选 media_kit：同一内核在四端都能解 HLS/FLV。
///
/// 这里额外处理三件事，针对实测中"画面灰/黑"的问题：
///   1. 未出画面前显示加载态（否则用户只看到灰块，无法判断是在缓冲还是失败）
///   2. 播放错误显示出来（原先只 debugPrint，界面上什么都看不到）
///   3. 8 秒内未出画面自动用 FLV 地址重试一次（HLS 在移动端偶发拉不起）
class PlayerView extends StatefulWidget {
  const PlayerView({
    super.key,
    required this.url,
    this.fallbackUrl,
    this.autoplay = true,
    this.muted = false,
    this.onState,
  });

  final String url;
  final String? fallbackUrl;
  final bool autoplay;
  final bool muted;
  final void Function(String state)? onState;

  @override
  State<PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends State<PlayerView> {
  late final Player _player;
  late final VideoController _controller;

  String _currentUrl = '';
  String? _error;
  bool _playing = false;
  bool _triedFallback = false;
  Timer? _stallTimer;
  StreamSubscription? _errSub;
  StreamSubscription? _playingSub;
  StreamSubscription? _widthSub;
  late final void Function() _pauser = () => _player.pause();

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    AudioFocus.register(_pauser);

    _errSub = _player.stream.error.listen((e) {
      if (!mounted) return;
      setState(() => _error = e);
      widget.onState?.call('error: $e');
      _tryFallback('播放错误');
    });
    _playingSub = _player.stream.playing.listen((v) {
      if (!mounted) return;
      setState(() => _playing = v);
    });
    _widthSub = _player.stream.width.listen((w) {
      if (!mounted) return;
      if (w != null && w > 0) {
        _stallTimer?.cancel();
        setState(() => _error = null);
      }
    });

    _open(widget.url);
  }

  void _open(String url) {
    _currentUrl = url;
    _error = null;
    _playing = false;
    _stallTimer?.cancel();
    _stallTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && !_playing) _tryFallback('8 秒未出画面');
    });
    _player.setVolume(widget.muted ? 0 : 100);
    _player.open(Media(url), play: widget.autoplay);
    widget.onState?.call('opening $url');
  }

  void _tryFallback(String reason) {
    final fb = widget.fallbackUrl;
    if (_triedFallback || fb == null || fb.isEmpty || fb == _currentUrl) return;
    _triedFallback = true;
    widget.onState?.call('fallback($reason)');
    _open(fb);
  }

  @override
  void didUpdateWidget(covariant PlayerView old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _triedFallback = false;
      _open(widget.url);
    } else if (old.muted != widget.muted) {
      _player.setVolume(widget.muted ? 0 : 100);
    }
  }

  @override
  void dispose() {
    AudioFocus.unregister(_pauser);
    _stallTimer?.cancel();
    _errSub?.cancel();
    _playingSub?.cancel();
    _widthSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {

    return Stack(
      fit: StackFit.expand,
      children: [
        Video(controller: _controller, controls: AdaptiveVideoControls, fit: BoxFit.contain),
        if (!_playing && _error == null)
          const ColoredBox(
            color: Colors.black54,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: Colors.white),
                  SizedBox(height: 12),
                  Text('正在连接画面…', style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
          ),
        if (_error != null)
          ColoredBox(
            color: Colors.black87,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline, color: Colors.white70),
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
