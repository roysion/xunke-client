import 'package:flutter/material.dart';

/// 标题过长时慢速向左滚动，短标题保持静止。
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.velocity = 28, // 像素/秒
  });

  final String text;
  final TextStyle? style;
  final double velocity;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this);
  double _textWidth = 0;
  double _boxWidth = 0;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _sync() {
    if (_textWidth <= _boxWidth + 4) {
      _c.stop();
      _c.value = 0;
      return;
    }
    final distance = _textWidth - _boxWidth + 16;
    final ms = (distance / widget.velocity * 1000).clamp(2000, 30000).round();
    _c.duration = Duration(milliseconds: ms + 1200);
    if (!_c.isAnimating) _c.repeat(reverse: true);
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, box) {
        _boxWidth = box.maxWidth;
        return ClipRect(
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final text = Text(widget.text, style: style, maxLines: 1, softWrap: false);
              return Stack(
                alignment: Alignment.centerLeft,
                children: [
                  // 用不可见文本测量宽度
                  Opacity(
                    opacity: 0,
                    child: LayoutBuilder(builder: (context, tb) {
                      final w = tb.maxWidth.isFinite ? tb.maxWidth : 0.0;
                      if (w != _textWidth && w > 0) {
                        _textWidth = w;
                        WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
                      }
                      return text;
                    }),
                  ),
                  Transform.translate(
                    offset: Offset(-(_c.value * (_textWidth - _boxWidth + 16)).clamp(0.0, double.infinity), 0),
                    child: text,
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
