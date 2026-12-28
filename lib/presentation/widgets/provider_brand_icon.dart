import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/preset_providers.dart';

/// 服务商原厂风格矢量图标（纯本地 `CustomPainter` 绘制，零网络依赖、全分辨率清晰）。
class ProviderBrandIcon extends StatelessWidget {
  const ProviderBrandIcon({
    super.key,
    required this.name,
    this.baseUrl = '',
    this.iconKey,
    this.size = 40,
  });

  final String name;
  final String baseUrl;
  final String? iconKey;
  final double size;

  static Color _fallbackColor(String name) {
    const palette = [
      Color(0xFFE67E22),
      Color(0xFF4285F4),
      Color(0xFF8E44AD),
      Color(0xFF07C160),
      Color(0xFFE74C3C),
      Color(0xFF16A085),
      Color(0xFF34495E),
      Color(0xFFD35400),
    ];
    if (name.isEmpty) return palette[0];
    return palette[name.hashCode.abs() % palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final key = (iconKey != null && iconKey!.isNotEmpty)
        ? iconKey!
        : detectProviderIconKey(name: name, baseUrl: baseUrl);

    if (key.isEmpty) {
      final ch = name.trim().isEmpty
          ? '?'
          : name.trim().characters.first.toUpperCase();
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: _fallbackColor(name),
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: Text(
          ch,
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.44,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _ProviderLogoPainter(key)),
    );
  }
}

class _ProviderLogoPainter extends CustomPainter {
  const _ProviderLogoPainter(this.key);

  final String key;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final c = Offset(w / 2, h / 2);
    final r = math.min(w, h) / 2;

    switch (key) {
      case 'gemini':
        _paintGemini(canvas, c, r);
      case 'openai':
        _paintBg(canvas, c, r, const Color(0xFF10A37F));
        _paintOpenAi(canvas, c, r * 0.62);
      case 'deepseek':
        _paintBg(canvas, c, r, const Color(0xFF4D6BFE));
        _paintDeepSeek(canvas, c, r * 0.62);
      case 'siliconflow':
        _paintBg(canvas, c, r, const Color(0xFF00A8E8));
        _paintSiliconFlow(canvas, c, r * 0.62);
      case 'kimi':
        _paintBg(canvas, c, r, const Color(0xFF1A1B2E));
        _paintKimi(canvas, c, r * 0.56);
      case 'zhipu':
        _paintBg(canvas, c, r, const Color(0xFF3B82F6));
        _paintZhipu(canvas, c, r * 0.54);
      case 'qwen':
        _paintBg(canvas, c, r, const Color(0xFFFF6A00));
        _paintQwen(canvas, c, r * 0.60);
      case 'ollama':
        _paintBg(canvas, c, r, const Color(0xFF1E1E1E));
        _paintOllama(canvas, c, r * 0.56);
      case 'groq':
        _paintBg(canvas, c, r, const Color(0xFFF55036));
        _paintGroq(canvas, c, r * 0.56);
      case 'doubao':
        _paintBg(canvas, c, r, const Color(0xFF165DFF));
        _paintDoubao(canvas, c, r * 0.56);
      default:
        _paintBg(canvas, c, r, const Color(0xFF546E7A));
    }
  }

  void _paintBg(Canvas canvas, Offset c, double r, Color color) {
    canvas.drawCircle(c, r, Paint()..color = color);
  }

  /// Google Gemini：浅底圆环 + 蓝紫粉渐变四角星。
  void _paintGemini(Canvas canvas, Offset c, double r) {
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFFF1F3F4));
    final sr = r * 0.72;
    final path = _fourPointStar(c, sr);
    final shader = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFF4285F4),
        Color(0xFF9B72CB),
        Color(0xFFD96570),
      ],
    ).createShader(Rect.fromCircle(center: c, radius: sr));
    canvas.drawPath(path, Paint()..shader = shader);
  }

  /// OpenAI：6 叶交织花结。
  void _paintOpenAi(Canvas canvas, Offset c, double s) {
    final p = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.14
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    for (int i = 0; i < 6; i++) {
      final oval = Rect.fromCenter(
        center: Offset(0, -s * 0.28),
        width: s * 0.42,
        height: s * 0.70,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(oval, Radius.circular(s * 0.21)),
        p,
      );
      canvas.rotate(math.pi / 3);
    }
    canvas.restore();
  }

  /// DeepSeek：简约蓝鲸剪影。
  void _paintDeepSeek(Canvas canvas, Offset c, double s) {
    final body = Path()
      ..moveTo(c.dx - s * 0.80, c.dy + s * 0.10)
      ..cubicTo(
        c.dx - s * 0.50,
        c.dy - s * 0.55,
        c.dx + s * 0.35,
        c.dy - s * 0.55,
        c.dx + s * 0.65,
        c.dy - s * 0.05,
      )
      ..lineTo(c.dx + s * 0.90, c.dy - s * 0.32)
      ..lineTo(c.dx + s * 0.76, c.dy + s * 0.15)
      ..cubicTo(
        c.dx + s * 0.40,
        c.dy + s * 0.62,
        c.dx - s * 0.50,
        c.dy + s * 0.58,
        c.dx - s * 0.80,
        c.dy + s * 0.10,
      )
      ..close();
    canvas.drawPath(body, Paint()..color = Colors.white);
    canvas.drawCircle(
      Offset(c.dx - s * 0.32, c.dy - s * 0.02),
      s * 0.09,
      Paint()..color = const Color(0xFF4D6BFE),
    );
  }

  /// SiliconFlow：层叠流动棱镜。
  void _paintSiliconFlow(Canvas canvas, Offset c, double s) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.16
      ..strokeJoin = StrokeJoin.round;
    final top = Path()
      ..moveTo(c.dx, c.dy - s * 0.72)
      ..lineTo(c.dx + s * 0.70, c.dy - s * 0.22)
      ..lineTo(c.dx, c.dy + s * 0.28)
      ..lineTo(c.dx - s * 0.70, c.dy - s * 0.22)
      ..close();
    canvas.drawPath(top, Paint()..color = Colors.white);
    final wave = Path()
      ..moveTo(c.dx - s * 0.68, c.dy + s * 0.22)
      ..lineTo(c.dx, c.dy + s * 0.68)
      ..lineTo(c.dx + s * 0.68, c.dy + s * 0.22);
    canvas.drawPath(wave, paint);
  }

  /// Kimi（月之暗面）：新月 + 星点。
  void _paintKimi(Canvas canvas, Offset c, double s) {
    final outer = Path()
      ..addOval(Rect.fromCircle(center: c, radius: s * 0.78));
    final cut = Path()
      ..addOval(
        Rect.fromCircle(
          center: Offset(c.dx + s * 0.32, c.dy - s * 0.20),
          radius: s * 0.62,
        ),
      );
    final moon = Path.combine(PathOperation.difference, outer, cut);
    canvas.drawPath(moon, Paint()..color = Colors.white);
    canvas.drawCircle(
      Offset(c.dx + s * 0.42, c.dy - s * 0.38),
      s * 0.14,
      Paint()..color = const Color(0xFF9E8CFF),
    );
  }

  /// 智谱 GLM：几何 Z 字缎带。
  void _paintZhipu(Canvas canvas, Offset c, double s) {
    final p = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.24
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(c.dx - s * 0.56, c.dy - s * 0.52)
      ..lineTo(c.dx + s * 0.56, c.dy - s * 0.52)
      ..lineTo(c.dx - s * 0.56, c.dy + s * 0.52)
      ..lineTo(c.dx + s * 0.56, c.dy + s * 0.52);
    canvas.drawPath(path, p);
  }

  /// 通义千问：四角星辉。
  void _paintQwen(Canvas canvas, Offset c, double s) {
    canvas.drawPath(_fourPointStar(c, s * 0.85), Paint()..color = Colors.white);
    canvas.drawCircle(c, s * 0.18, Paint()..color = const Color(0xFFFF6A00));
  }

  /// Ollama：简约羊驼剪影。
  void _paintOllama(Canvas canvas, Offset c, double s) {
    final earL = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(c.dx - s * 0.28, c.dy - s * 0.55),
        width: s * 0.24,
        height: s * 0.52,
      ),
      Radius.circular(s * 0.12),
    );
    final earR = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(c.dx + s * 0.28, c.dy - s * 0.55),
        width: s * 0.24,
        height: s * 0.52,
      ),
      Radius.circular(s * 0.12),
    );
    final head = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(c.dx, c.dy + s * 0.08),
        width: s * 0.92,
        height: s * 0.86,
      ),
      Radius.circular(s * 0.42),
    );
    final white = Paint()..color = Colors.white;
    canvas.drawRRect(earL, white);
    canvas.drawRRect(earR, white);
    canvas.drawRRect(head, white);
    final dark = Paint()..color = const Color(0xFF1E1E1E);
    canvas.drawCircle(Offset(c.dx - s * 0.20, c.dy + s * 0.02), s * 0.07, dark);
    canvas.drawCircle(Offset(c.dx + s * 0.20, c.dy + s * 0.02), s * 0.07, dark);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(c.dx, c.dy + s * 0.22),
        width: s * 0.26,
        height: s * 0.18,
      ),
      dark,
    );
  }

  /// Groq：极速闪电。
  void _paintGroq(Canvas canvas, Offset c, double s) {
    final bolt = Path()
      ..moveTo(c.dx + s * 0.14, c.dy - s * 0.82)
      ..lineTo(c.dx - s * 0.50, c.dy + s * 0.08)
      ..lineTo(c.dx + s * 0.02, c.dy + s * 0.08)
      ..lineTo(c.dx - s * 0.14, c.dy + s * 0.82)
      ..lineTo(c.dx + s * 0.50, c.dy - s * 0.08)
      ..lineTo(c.dx - s * 0.02, c.dy - s * 0.08)
      ..close();
    canvas.drawPath(bolt, Paint()..color = Colors.white);
  }

  /// 火山方舟豆包：双峰帆影。
  void _paintDoubao(Canvas canvas, Offset c, double s) {
    final p1 = Path()
      ..moveTo(c.dx - s * 0.65, c.dy + s * 0.52)
      ..lineTo(c.dx - s * 0.10, c.dy - s * 0.62)
      ..lineTo(c.dx + s * 0.25, c.dy + s * 0.52)
      ..close();
    final p2 = Path()
      ..moveTo(c.dx - s * 0.05, c.dy + s * 0.52)
      ..lineTo(c.dx + s * 0.35, c.dy - s * 0.28)
      ..lineTo(c.dx + s * 0.70, c.dy + s * 0.52)
      ..close();
    canvas.drawPath(p1, Paint()..color = Colors.white);
    canvas.drawPath(p2, Paint()..color = Colors.white.withValues(alpha: 0.72));
  }

  Path _fourPointStar(Offset c, double r) {
    final inner = r * 0.22;
    return Path()
      ..moveTo(c.dx, c.dy - r)
      ..quadraticBezierTo(c.dx + inner * 0.3, c.dy - inner * 0.3, c.dx + r, c.dy)
      ..quadraticBezierTo(c.dx + inner * 0.3, c.dy + inner * 0.3, c.dx, c.dy + r)
      ..quadraticBezierTo(c.dx - inner * 0.3, c.dy + inner * 0.3, c.dx - r, c.dy)
      ..quadraticBezierTo(c.dx - inner * 0.3, c.dy - inner * 0.3, c.dx, c.dy - r)
      ..close();
  }

  @override
  bool shouldRepaint(covariant _ProviderLogoPainter oldDelegate) =>
      oldDelegate.key != key;
}
