import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'tp_text.dart';

/// TailPhone 的品牌标志：手机轮廓与一条收束为琥珀圆点的尾迹。
///
/// 图形以 1024px 透明 PNG 作为资源，
/// 在 16–48px 的界面尺寸下由系统按设备像素比缩放，保证与图标一致。
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 40,
    this.monochrome = false,
  });

  final double size;

  /// 使用纯薄荷青单色版本（深色底、极小尺寸或需要单色印刷时）。
  final bool monochrome;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: tr('TailPhone 标志'),
      image: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Image.asset(
          monochrome ? 'assets/brand/tailphone_mark_mint.png' : 'assets/brand/tailphone_mark.png',
          width: size,
          height: size,
          filterQuality: FilterQuality.high,
          isAntiAlias: true,
          excludeFromSemantics: true,
          errorBuilder: (context, error, stack) => Icon(
            Icons.smartphone_rounded,
            size: size * 0.8,
            color: context.tp.primary,
          ),
        ),
      ),
    );
  }
}

class BrandLockup extends StatelessWidget {
  const BrandLockup({
    super.key,
    this.onDark = false,
    this.compact = false,
    this.showBadge = true,
  });

  final bool onDark;
  final bool compact;
  final bool showBadge;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final ink = onDark ? const Color(0xFFF2FAF7) : c.ink;
    // 资源已裁掉画布留白，这里的尺寸即图形本身的高度。
    final markSize = compact ? 26.0 : 31.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        BrandMark(size: markSize, monochrome: onDark),
        SizedBox(width: compact ? 8 : 10),
        TpText(
          'TailPhone',
          style: TextStyle(
            fontFamily: 'Manrope',
            fontSize: compact ? 19 : 22,
            height: 1,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.8,
            color: ink,
          ),
        ),
        if (showBadge && !compact) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: onDark
                  ? Colors.white.withValues(alpha: 0.12)
                  : c.primarySoft,
              borderRadius: BorderRadius.circular(7),
            ),
            child: TpText(
              'DIRECT',
              style: TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: onDark ? const Color(0xFF64E8CF) : c.primary,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 欢迎页和 Tailnet 节点的装饰性拓扑图。它只表达结构，不暗示真实连接状态。
class NetworkMesh extends StatelessWidget {
  const NetworkMesh({super.key, this.height = 210});

  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _NetworkMeshPainter(
          line: const Color(0xFF9BEADB).withValues(alpha: 0.24),
          glow: c.primaryBright,
          node: const Color(0xFFF2FAF7),
          accent: c.accentBright,
        ),
      ),
    );
  }
}

class _NetworkMeshPainter extends CustomPainter {
  const _NetworkMeshPainter({
    required this.line,
    required this.glow,
    required this.node,
    required this.accent,
  });

  final Color line;
  final Color glow;
  final Color node;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final center = Offset(w * 0.5, h * 0.53);
    final nodes = <Offset>[
      Offset(w * 0.14, h * 0.28),
      Offset(w * 0.84, h * 0.20),
      Offset(w * 0.87, h * 0.72),
      Offset(w * 0.18, h * 0.80),
      Offset(w * 0.56, h * 0.09),
    ];

    // 背景大圆弧。
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = line.withValues(alpha: 0.25);
    canvas.drawCircle(center, h * 0.38, ring);
    canvas.drawCircle(center, h * 0.58, ring..color = line.withValues(alpha: 0.14));
    for (var i = 0; i < 28; i++) {
      final angle = i * math.pi / 14;
      final p1 = center + Offset(math.cos(angle), math.sin(angle)) * (h * 0.43);
      final p2 = center + Offset(math.cos(angle), math.sin(angle)) * (h * 0.46);
      canvas.drawLine(p1, p2, ring..color = line.withValues(alpha: 0.18));
    }

    final curve = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..color = line;
    for (final endpoint in nodes) {
      final mid = Offset((center.dx + endpoint.dx) / 2, (center.dy + endpoint.dy) / 2 - 18);
      final path = Path()
        ..moveTo(center.dx, center.dy)
        ..quadraticBezierTo(mid.dx, mid.dy, endpoint.dx, endpoint.dy);
      canvas.drawPath(path, curve);
      canvas.drawCircle(endpoint, 11, Paint()..color = glow.withValues(alpha: 0.09));
      canvas.drawCircle(endpoint, 5, Paint()..color = node);
      canvas.drawCircle(endpoint, 2.3, Paint()..color = glow);
    }

    // 中央主控节点。
    final halo = Paint()
      ..shader = RadialGradient(
        colors: [glow.withValues(alpha: 0.32), glow.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: h * 0.23));
    canvas.drawCircle(center, h * 0.23, halo);
    canvas.drawCircle(center, h * 0.115, Paint()..color = const Color(0xFF113D38));
    canvas.drawCircle(
      center,
      h * 0.115,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = glow.withValues(alpha: 0.7),
    );
    canvas.drawCircle(center, 15, Paint()..color = node);
    canvas.drawCircle(center + const Offset(0, 0), 6, Paint()..color = accent);
  }

  @override
  bool shouldRepaint(covariant _NetworkMeshPainter oldDelegate) =>
      oldDelegate.glow != glow || oldDelegate.accent != accent;
}
