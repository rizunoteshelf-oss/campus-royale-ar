import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../core/geo_math.dart';
import '../core/models.dart';
import '../services/person_detector_service.dart';

/// Draws live on-device AI person detection bounding boxes & head-zone indicator.
class PersonBoxesPainter extends CustomPainter {
  const PersonBoxesPainter({required this.boxes});

  final List<DetectedPersonBox> boxes;

  @override
  void paint(Canvas canvas, Size size) {
    for (final box in boxes) {
      final rect = Rect.fromLTRB(
        box.rect.left * size.width,
        box.rect.top * size.height,
        box.rect.right * size.width,
        box.rect.bottom * size.height,
      );
      final locked = box.coversCrosshair;
      final headLock = box.isCrosshairInHeadZone;
      final color = headLock
          ? const Color(0xFFEF4444)
          : locked
              ? const Color(0xFFFACC15)
              : const Color(0xFF22D3EE);

      final paint = Paint()
        ..color = color.withValues(alpha: locked ? 0.95 : 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = locked ? 2.5 : 1.5;
      canvas.drawRect(rect, paint);

      // Subtle head-zone divider line (top 28%).
      final headY = rect.top + rect.height * 0.28;
      canvas.drawLine(
        Offset(rect.left, headY),
        Offset(rect.right, headY),
        Paint()
          ..color = color.withValues(alpha: 0.4)
          ..strokeWidth = 1.0,
      );

      final label = headLock
          ? 'HEAD ${(box.confidence * 100).round()}%'
          : 'TARGET ${(box.confidence * 100).round()}%';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.w900,
            backgroundColor: Colors.black54,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(rect.left, math.max(0, rect.top - 14)));
    }
  }

  @override
  bool shouldRepaint(covariant PersonBoxesPainter oldDelegate) =>
      oldDelegate.boxes != boxes;
}

/// Renders photorealistic transparent FPS weapon PNGs with subtle breathing sway,
/// dynamic recoil kickback, volumetric muzzle flash bloom, and brass shell sparks.
class RealisticWeaponOverlay extends StatelessWidget {
  const RealisticWeaponOverlay({
    super.key,
    required this.weapon,
    required this.muzzleFlashAlpha,
    required this.recoilOffset,
    required this.swayPhase,
  });

  final WeaponSpec weapon;
  final double muzzleFlashAlpha;
  final double recoilOffset;
  final double swayPhase;

  String get _assetPath => switch (weapon.id) {
        'ump_smg' => 'assets/weapons/ump_smg.png',
        'kar_dmr' => 'assets/weapons/kar_dmr.png',
        'sg_pump' => 'assets/weapons/sg_pump.png',
        _ => 'assets/weapons/m4_ar.png',
      };

  // Muzzle tip relative to the weapon image container (0..1).
  Offset get _muzzleTip => switch (weapon.id) {
        'ump_smg' => const Offset(0.18, 0.28),
        'kar_dmr' => const Offset(0.06, 0.26),
        'sg_pump' => const Offset(0.12, 0.30),
        _ => const Offset(0.07, 0.28),
      };

  @override
  Widget build(BuildContext context) {
    final swayX = math.sin(swayPhase) * 5.0;
    final swayY = math.cos(swayPhase * 2.0) * 3.0;
    final kickX = recoilOffset * 12.0;
    final kickY = recoilOffset * 26.0;
    final rot = recoilOffset * 0.055;

    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth * (weapon.id == 'ump_smg' ? 0.80 : 0.94);
          final h = w * 0.56;
          final left = constraints.maxWidth - w * 0.86 + swayX + kickX;
          // Sit cleanly above the bottom tactical HUD bar (zero overlap!).
          final bottom = 152.0 - swayY - kickY;

          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: left,
                bottom: bottom,
                width: w,
                height: h,
                child: Transform.rotate(
                  angle: rot,
                  alignment: Alignment.bottomRight,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Volumetric muzzle flash bloom right at the barrel tip.
                      if (muzzleFlashAlpha > 0.03)
                        Positioned(
                          left: w * _muzzleTip.dx - 55,
                          top: h * _muzzleTip.dy - 55,
                          child: CustomPaint(
                            size: const Size(110, 110),
                            painter: _MuzzleFlashPainter(alpha: muzzleFlashAlpha),
                          ),
                        ),
                      // Subtle brass shell ejection spark near receiver.
                      if (muzzleFlashAlpha > 0.15)
                        Positioned(
                          left: w * 0.55 + (1.0 - muzzleFlashAlpha) * 48,
                          top: h * 0.38 - math.sin(muzzleFlashAlpha * math.pi) * 26,
                          child: Transform.rotate(
                            angle: (1.0 - muzzleFlashAlpha) * 3.5,
                            child: Container(
                              width: 11,
                              height: 4,
                              decoration: BoxDecoration(
                                color: const Color(0xFFFBBF24)
                                    .withValues(alpha: muzzleFlashAlpha),
                                borderRadius: BorderRadius.circular(2),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x88F59E0B),
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      // Soft warm flash illumination tint on gun when firing.
                      Image.asset(
                        _assetPath,
                        width: w,
                        height: h,
                        fit: BoxFit.contain,
                        alignment: Alignment.bottomRight,
                        color: muzzleFlashAlpha > 0.05
                            ? Color(0xFFFFD166).withValues(alpha: muzzleFlashAlpha * 0.22)
                            : null,
                        colorBlendMode: BlendMode.srcATop,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MuzzleFlashPainter extends CustomPainter {
  const _MuzzleFlashPainter({required this.alpha});

  final double alpha;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    // Outer fiery bloom.
    final outer = Paint()
      ..color = const Color(0xFFFF7B00).withValues(alpha: alpha * 0.72)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22);
    canvas.drawCircle(c, 36 * (0.7 + alpha * 0.4), outer);

    // Jagged plasma star burst.
    final star = Path();
    for (var i = 0; i < 12; i++) {
      final angle = i * math.pi / 6;
      final r = i.isEven ? 48.0 * alpha : 15.0 * alpha;
      final x = c.dx + math.cos(angle) * r;
      final y = c.dy + math.sin(angle) * r;
      if (i == 0) {
        star.moveTo(x, y);
      } else {
        star.lineTo(x, y);
      }
    }
    star.close();
    canvas.drawPath(star, Paint()..color = const Color(0xFFFFE599).withValues(alpha: alpha));
    canvas.drawCircle(c, 12 * alpha, Paint()..color = Colors.white.withValues(alpha: alpha));
  }

  @override
  bool shouldRepaint(covariant _MuzzleFlashPainter oldDelegate) =>
      oldDelegate.alpha != alpha;
}

/// Draws a sleek 2.5D tactical weapon silhouette + dynamic muzzle flash.
class WeaponViewmodelPainter extends CustomPainter {
  const WeaponViewmodelPainter({
    required this.weapon,
    required this.muzzleFlashAlpha,
    required this.recoilOffset,
  });

  final WeaponSpec weapon;
  final double muzzleFlashAlpha;
  final double recoilOffset;

  @override
  void paint(Canvas canvas, Size size) {
    final accent = Color(weapon.accentHex);
    final bodyPaint = Paint()
      ..color = const Color(0xFF10151C)
      ..style = PaintingStyle.fill;
    final edgePaint = Paint()
      ..color = const Color(0xFF334155)
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;
    final accentPaint = Paint()
      ..color = accent.withValues(alpha: 0.9)
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;

    canvas.save();
    // Shift weapon slightly right & apply recoil kick downward/right.
    final baseX = size.width * 0.56 + recoilOffset * 10;
    final baseY = size.height * 0.96 + recoilOffset * 26;
    canvas.translate(baseX, baseY);
    canvas.rotate(-0.14 + recoilOffset * 0.08);

    // Muzzle flash behind barrel tip.
    if (muzzleFlashAlpha > 0.02) {
      final flashCenter = const Offset(-135, -195);
      final glow = Paint()
        ..color = const Color(0xFFFFB703).withValues(alpha: muzzleFlashAlpha * 0.75)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26);
      canvas.drawCircle(flashCenter, 42 * (0.7 + muzzleFlashAlpha * 0.5), glow);

      final core = Paint()
        ..color = Colors.white.withValues(alpha: muzzleFlashAlpha);
      final star = Path();
      for (var i = 0; i < 8; i++) {
        final angle = i * math.pi / 4;
        final r = i.isEven ? 48.0 * muzzleFlashAlpha : 16.0 * muzzleFlashAlpha;
        final x = flashCenter.dx + math.cos(angle) * r;
        final y = flashCenter.dy + math.sin(angle) * r;
        if (i == 0) {
          star.moveTo(x, y);
        } else {
          star.lineTo(x, y);
        }
      }
      star.close();
      canvas.drawPath(star, core);
    }

    // Receiver body (2.5D angled perspective).
    final receiver = Path()
      ..moveTo(55, 10)
      ..lineTo(-95, -135)
      ..lineTo(-70, -162)
      ..lineTo(95, -25)
      ..close();
    canvas.drawPath(receiver, bodyPaint);
    canvas.drawPath(receiver, edgePaint);

    // Barrel + suppressor.
    final barrelLen = weapon.id == 'kar_dmr' ? 1.25 : (weapon.id == 'ump_smg' ? 0.75 : 1.0);
    final barrel = Path()
      ..moveTo(-80, -145)
      ..lineTo(-80 - 65 * barrelLen, -145 - 60 * barrelLen)
      ..lineTo(-68 - 65 * barrelLen, -157 - 60 * barrelLen)
      ..lineTo(-68, -157)
      ..close();
    canvas.drawPath(barrel, Paint()..color = const Color(0xFF0A0E14));
    canvas.drawPath(barrel, edgePaint);

    // Holographic sight frame.
    final optic = Path()
      ..moveTo(-18, -108)
      ..lineTo(-34, -124)
      ..lineTo(-10, -148)
      ..lineTo(10, -130)
      ..close();
    canvas.drawPath(optic, Paint()..color = const Color(0xFF0F172A).withValues(alpha: 0.75));
    canvas.drawPath(optic, accentPaint);

    // Glowing holographic rail stripe.
    canvas.drawLine(
      const Offset(45, -12),
      const Offset(-62, -120),
      accentPaint,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant WeaponViewmodelPainter oldDelegate) =>
      oldDelegate.muzzleFlashAlpha != muzzleFlashAlpha ||
      oldDelegate.recoilOffset != recoilOffset ||
      oldDelegate.weapon.id != weapon.id;
}

/// Center crosshair + expanding hit marker + directional red damage arc.
class TacticalReticlePainter extends CustomPainter {
  const TacticalReticlePainter({
    required this.accentColor,
    required this.hitMarkerAlpha,
    required this.isHeadshotHit,
    required this.recoilSpread,
    required this.damageArcAlpha,
    required this.damageArcRelativeDeg,
  });

  final Color accentColor;
  final double hitMarkerAlpha;
  final bool isHeadshotHit;
  final double recoilSpread;
  final double damageArcAlpha;
  final double damageArcRelativeDeg;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final gap = 8.0 + recoilSpread * 12.0;
    const len = 10.0;

    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.92)
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    // 4-tick dynamic crosshair.
    canvas.drawLine(Offset(c.dx - gap - len, c.dy), Offset(c.dx - gap, c.dy), paint);
    canvas.drawLine(Offset(c.dx + gap, c.dy), Offset(c.dx + gap + len, c.dy), paint);
    canvas.drawLine(Offset(c.dx, c.dy - gap - len), Offset(c.dx, c.dy - gap), paint);
    canvas.drawLine(Offset(c.dx, c.dy + gap), Offset(c.dx, c.dy + gap + len), paint);
    canvas.drawCircle(c, 2.2, Paint()..color = accentColor);

    // Hit marker X.
    if (hitMarkerAlpha > 0.05) {
      final hmColor = (isHeadshotHit ? const Color(0xFFEF4444) : Colors.white)
          .withValues(alpha: hitMarkerAlpha);
      final hmPaint = Paint()
        ..color = hmColor
        ..strokeWidth = isHeadshotHit ? 3.2 : 2.4
        ..strokeCap = StrokeCap.round;
      const s = 14.0;
      const i = 5.0;
      canvas.drawLine(Offset(c.dx - s, c.dy - s), Offset(c.dx - i, c.dy - i), hmPaint);
      canvas.drawLine(Offset(c.dx + s, c.dy - s), Offset(c.dx + i, c.dy - i), hmPaint);
      canvas.drawLine(Offset(c.dx - s, c.dy + s), Offset(c.dx - i, c.dy + i), hmPaint);
      canvas.drawLine(Offset(c.dx + s, c.dy + s), Offset(c.dx + i, c.dy + i), hmPaint);
    }

    // Directional incoming damage arc.
    if (damageArcAlpha > 0.05) {
      final arcRect = Rect.fromCircle(center: c, radius: 74);
      final startRad = (damageArcRelativeDeg - 90 - 22) * math.pi / 180.0;
      final arcPaint = Paint()
        ..color = const Color(0xFFEF4444).withValues(alpha: damageArcAlpha * 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.0
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(arcRect, startRad, 44 * math.pi / 180.0, false, arcPaint);
    }
  }

  @override
  bool shouldRepaint(covariant TacticalReticlePainter oldDelegate) => true;
}

/// Top compass bearing tape showing direction of nearest enemies & airdrop.
class CompassTapeWidget extends StatelessWidget {
  const CompassTapeWidget({
    super.key,
    required this.headingDeg,
    required this.selfPos,
    required this.enemies,
    required this.airdrops,
  });

  final double headingDeg;
  final GeoCoord selfPos;
  final List<PlayerState> enemies;
  final List<LootItem> airdrops;

  @override
  Widget build(BuildContext context) {
    final labels = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    return Container(
      height: 36,
      margin: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.58),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white24),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            double xForBearing(double b) {
              final delta = GeoMath.wrapAngleDeltaDeg(b, headingDeg);
              return (w / 2) + (delta / 65.0) * (w / 2);
            }

            return Stack(
              children: [
                // Center tick
                Positioned(
                  left: w / 2 - 1,
                  top: 0,
                  bottom: 0,
                  child: Container(width: 2, color: const Color(0xFF38BDF8)),
                ),
                // Cardinal directions
                for (var i = 0; i < labels.length; i++)
                  Builder(
                    builder: (_) {
                      final x = xForBearing(i * 45.0);
                      if (x < -20 || x > w + 20) return const SizedBox.shrink();
                      return Positioned(
                        left: x - 14,
                        top: 9,
                        child: SizedBox(
                          width: 28,
                          child: Text(
                            labels[i],
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: labels[i] == 'N'
                                  ? const Color(0xFFF59E0B)
                                  : Colors.white70,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                // Enemy bearing diamonds
                for (final e in enemies)
                  Builder(
                    builder: (_) {
                      final b = GeoMath.initialBearingDeg(selfPos, e.position);
                      final x = xForBearing(b);
                      if (x < 0 || x > w) return const SizedBox.shrink();
                      return Positioned(
                        left: x - 5,
                        bottom: 3,
                        child: Container(
                          width: 10,
                          height: 6,
                          decoration: BoxDecoration(
                            color: const Color(0xFFEF4444),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      );
                    },
                  ),
                // Airdrop bearing markers
                for (final a in airdrops)
                  Builder(
                    builder: (_) {
                      final b = GeoMath.initialBearingDeg(selfPos, a.position);
                      final x = xForBearing(b);
                      if (x < 0 || x > w) return const SizedBox.shrink();
                      return Positioned(
                        left: x - 5,
                        top: 3,
                        child: Container(
                          width: 10,
                          height: 6,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFACC15),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
