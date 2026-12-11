import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../audio_focus.dart';

/// 原生 HLS 播放器（iOS=AVPlayer，Android=ExoPlayer）。
///
/// 为什么要有它：media_kit(libmpv) 在 iOS 上实测"playing=true 但不出画面"，
/// 而 HLS 是平台最擅长的格式，交给系统播放器最稳。
/// FLV/其他格式仍由 media_kit 负责（见 PlayerView）。
class NativeHlsView extends StatefulWidget {
  const NativeHlsView({super.key, required this.url, this.muted = false});

  final String url;
  final bool muted;

  @override
  State<NativeHlsView> createState() => _NativeHlsViewState();
}

class _NativeHlsViewState extends State<NativeHlsView> {
  VideoPlayerController? _c;
  String? _error;
  bool _ready = false;
  bool? _lastMuted;
  late final void Function() _pauser = () => _c?.pause();

  @override
  void initState() {
    super.initState();
    AudioFocus.register(_pauser);
    _open();
  }

  Future<void> _open() async {
    final old = _c;
    _c = null;
    _ready = false;
    _error = null;
    old?.dispose();
    final controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
    if (mounted) setState(() => _c = controller);
    try {
      await controller.initialize();
      await controller.setLooping(true);
      await controller.setVolume(widget.muted ? 0 : 1);
      await controller.play();
      if (!mounted) return;
      setState(() => _ready = true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  @override
  void didUpdateWidget(covariant NativeHlsView old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _open();
    } else if (old.muted != widget.muted) {
      _c?.setVolume(widget.muted ? 0 : 1);
    }
  }

  @override
  void dispose() {
    AudioFocus.unregister(_pauser);
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 兜底：每次重建都重新应用音量，避免上游状态变化时漏设导致两路声音叠加
    // 只在静音状态真正变化时设置音量，避免频繁调用导致音频卡顿
    if (_lastMuted != widget.muted) {
      _lastMuted = widget.muted;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _c?.setVolume(widget.muted ? 0 : 1);
      });
    }
    if (_error != null) {
      return ColoredBox(
        color: Colors.black87,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(_error!, textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 11)),
          ),
        ),
      );
    }
    final c = _c;
    if (c == null || !_ready) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
              SizedBox(height: 8),
              Text('连接中…', style: TextStyle(color: Colors.white70, fontSize: 11)),
            ],
          ),
        ),
      );
    }
    return SizedBox.expand(
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          width: c.value.size.width,
          height: c.value.size.height,
          child: VideoPlayer(c),
        ),
      ),
    );
  }
}

/// 判断是否应该走原生 HLS 播放器。
bool shouldUseNativePlayer(String url) {
  if (kIsWeb) return false;
  final mobile = defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;
  return mobile && url.contains('.m3u8');
}
