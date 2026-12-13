import 'package:flutter/material.dart';

/// 标题过长时慢速横向滚动，短标题保持静止。
///
/// 两个关键点：
///   1. 用 TextPainter 测**文字宽度**（LayoutBuilder 给的是容器宽度）
///   2. 文本放进 SizedBox(width: 文字宽度)，否则仍会被父级约束截断
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.velocity = 26,
  });

  final String text;
  final TextStyle? style;
  final double velocity;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this);
  double _distance = 0;
  double _textWidth = 0;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _configure(double boxWidth) {
    final overflow = _textWidth - boxWidth;
    if (overflow <= 2) {
      _distance = 0;
      if (_c.isAnimating) _c.stop();
      if (_c.value != 0) _c.value = 0;
      return;
    }
    _distance = overflow + 8;
    final ms = (_distance / widget.velocity * 1000).clamp(1500, 40000).round();
    _c.duration = Duration(milliseconds: ms + 800);
    if (!_c.isAnimating) _c.repeat(reverse: true);
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? DefaultTextStyle.of(context).style;

    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 1,
          textDirection: Directionality.of(context),
        )..layout();
        _textWidth = painter.width;
        painter.dispose();

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _configure(box.maxWidth);
        });

        return ClipRect(
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) => Transform.translate(
              offset: Offset(-_c.value * _distance, 0),
              child: SizedBox(
                width: _textWidth,
                child: Text(
                  widget.text,
                  style: style,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
