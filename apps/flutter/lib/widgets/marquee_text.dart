import 'package:flutter/material.dart';

/// 标题过长时慢速横向滚动，短标题保持静止。
///
/// 关键点：必须用 TextPainter 测量**文字本身的宽度**，
/// 用 LayoutBuilder 拿到的是容器宽度，永远等于可用宽度 → 不会滚动。
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.velocity = 26, // 像素/秒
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

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _configure(double boxWidth, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: widget.text, style: style),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout();
    final textWidth = painter.width;
    painter.dispose();

    final overflow = textWidth - boxWidth;
    if (overflow <= 2) {
      _distance = 0;
      if (_c.isAnimating) _c.stop();
      if (_c.value != 0) _c.value = 0;
      return;
    }
    _distance = overflow + 8;
    final ms = (_distance / widget.velocity * 1000).clamp(1500, 30000).round();
    _c.duration = Duration(milliseconds: ms + 900);
    if (!_c.isAnimating) _c.repeat(reverse: true);
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, box) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _configure(box.maxWidth, style);
        });
        return ClipRect(
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) => Transform.translate(
              offset: Offset(-_c.value * _distance, 0),
              child: Text(
                widget.text,
                style: style,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.clip,
              ),
            ),
          ),
        );
      },
    );
  }
}
