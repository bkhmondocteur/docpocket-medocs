import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';

/// Bannière principale "Scanner rapidement" avec boîte 3D et faisceau laser vectoriel
class ScannerBannerCard extends StatelessWidget {
  final VoidCallback onTap;

  const ScannerBannerCard({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF2374F5), Color(0xFF0D4ED8)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF155CE0).withValues(alpha: 0.28),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Stack(
              children: [
                // Ondes douces en arrière-plan à droite
                Positioned.fill(
                  child: CustomPaint(painter: _BannerWavePainter()),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  child: Row(
                    children: [
                      // Icône cadre de scan dans carré translucide
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.20),
                            width: 1,
                          ),
                        ),
                        child: Center(
                          child: CustomPaint(
                            size: const Size(24, 24),
                            painter: _ScanReticlePainter(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        width: 1,
                        height: 44,
                        color: Colors.white.withValues(alpha: 0.24),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Scanner rapidement',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                  height: 1.15,
                                ),
                              ),
                            ),
                            SizedBox(height: 3),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Code-barres, QR ou DataMatrix',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: Color(0xFFE0ECFF),
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Illustration boîte médicament 3D scannée
                      SizedBox(
                        width: 78,
                        height: 66,
                        child: CustomPaint(painter: _ScannedBox3DPainter()),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BannerWavePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p1 = Paint()..color = Colors.white.withValues(alpha: 0.07);
    final path1 = Path()
      ..moveTo(size.width * 0.52, 0)
      ..quadraticBezierTo(size.width * 0.66, size.height * 0.55, size.width * 0.45, size.height)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(path1, p1);

    final p2 = Paint()..color = Colors.white.withValues(alpha: 0.06);
    final path2 = Path()
      ..moveTo(size.width * 0.72, 0)
      ..quadraticBezierTo(size.width * 0.60, size.height * 0.72, size.width * 0.88, size.height)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(path2, p2);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ScanReticlePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = Colors.white
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const c = 6.0;
    final w = size.width;
    final h = size.height;

    // 4 coins
    canvas.drawPath(
      Path()
        ..moveTo(2, c + 2)
        ..lineTo(2, 2)
        ..lineTo(c + 2, 2),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - c - 2, 2)
        ..lineTo(w - 2, 2)
        ..lineTo(w - 2, c + 2),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(2, h - c - 2)
        ..lineTo(2, h - 2)
        ..lineTo(c + 2, h - 2),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - c - 2, h - 2)
        ..lineTo(w - 2, h - 2)
        ..lineTo(w - 2, h - c - 2),
      stroke,
    );

    // Ligne laser centrale
    canvas.drawLine(
      Offset(5, h / 2),
      Offset(w - 5, h / 2),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ScannedBox3DPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    // Coordonnées isométriques de la boîte de médicament
    final topCenter = Offset(size.width * 0.52, size.height * 0.14);
    final midTop = Offset(size.width * 0.44, size.height * 0.36);
    final leftTop = Offset(size.width * 0.14, size.height * 0.25);
    final rightTop = Offset(size.width * 0.84, size.height * 0.25);

    final leftBot = Offset(size.width * 0.14, size.height * 0.72);
    final midBot = Offset(size.width * 0.44, size.height * 0.85);
    final rightBot = Offset(size.width * 0.84, size.height * 0.73);

    // Face supérieure
    final topFace = Path()
      ..moveTo(leftTop.dx, leftTop.dy)
      ..lineTo(topCenter.dx, topCenter.dy)
      ..lineTo(rightTop.dx, rightTop.dy)
      ..lineTo(midTop.dx, midTop.dy)
      ..close();
    canvas.drawPath(topFace, Paint()..color = const Color(0xFFEAF2FF));

    // Face gauche (blanche avec QR)
    final leftFace = Path()
      ..moveTo(leftTop.dx, leftTop.dy)
      ..lineTo(midTop.dx, midTop.dy)
      ..lineTo(midBot.dx, midBot.dy)
      ..lineTo(leftBot.dx, leftBot.dy)
      ..close();
    canvas.drawPath(leftFace, Paint()..color = Colors.white);

    // Face droite (bleu glacier avec croix médicale)
    final rightFace = Path()
      ..moveTo(midTop.dx, midTop.dy)
      ..lineTo(rightTop.dx, rightTop.dy)
      ..lineTo(rightBot.dx, rightBot.dy)
      ..lineTo(midBot.dx, midBot.dy)
      ..close();
    canvas.drawPath(rightFace, Paint()..color = const Color(0xFFC4DBFF));

    // Croix médicale bleue sur la face droite
    final cx = (midTop.dx + rightTop.dx) * 0.5;
    final cy = (midTop.dy + midBot.dy) * 0.48;
    final crossPaint = Paint()..color = const Color(0xFF2563EB);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: 11, height: 3.6), const Radius.circular(1)),
      crossPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: 3.6, height: 11), const Radius.circular(1)),
      crossPaint,
    );

    // Mini QR code stylisé sur la face gauche
    final qrPaint = Paint()..color = const Color(0xFF1E3A8A);
    final qx0 = leftTop.dx + 4.5;
    final qy0 = leftTop.dy + 6.5;
    for (int r = 0; r < 4; r++) {
      for (int c = 0; c < 4; c++) {
        if ((r + c) % 2 == 0 || (r == 0 && c == 1) || (r == 2 && c == 3)) {
          canvas.drawRect(
            Rect.fromLTWH(qx0 + c * 4.0, qy0 + r * 4.2 + c * 0.8, 2.7, 2.7),
            qrPaint,
          );
        }
      }
    }

    // Lueur + faisceau laser vert/cyan de scan
    final laserY = size.height * 0.56;
    canvas.drawLine(
      Offset(size.width * 0.06, laserY),
      Offset(size.width * 0.72, laserY + 4),
      Paint()
        ..color = const Color(0xFF67E8F9).withValues(alpha: 0.45)
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      Offset(size.width * 0.06, laserY),
      Offset(size.width * 0.72, laserY + 4),
      Paint()
        ..color = const Color(0xFF5EEAD4)
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );

    // Crochets blancs de visée autour de la zone QR
    final framePaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const fl = 8.0;
    final fx1 = size.width * 0.06;
    final fx2 = size.width * 0.60;
    final fy1 = size.height * 0.22;
    final fy2 = size.height * 0.88;

    canvas.drawPath(
      Path()
        ..moveTo(fx1, fy1 + fl)
        ..lineTo(fx1, fy1)
        ..lineTo(fx1 + fl, fy1),
      framePaint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(fx2 - fl, fy1)
        ..lineTo(fx2, fy1)
        ..lineTo(fx2, fy1 + fl),
      framePaint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(fx1, fy2 - fl)
        ..lineTo(fx1, fy2)
        ..lineTo(fx1 + fl, fy2),
      framePaint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(fx2 - fl, fy2)
        ..lineTo(fx2, fy2)
        ..lineTo(fx2, fy2 - fl),
      framePaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Filigrane vectoriel de flacon de médicament pour la carte "Périmés"
class ExpiredBottleWatermarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final capPaint = Paint()..color = const Color(0xFFFCA5A5).withValues(alpha: 0.65);
    final bodyPaint = Paint()..color = const Color(0xFFFCA5A5).withValues(alpha: 0.45);
    final crossPaint = Paint()..color = Colors.white.withValues(alpha: 0.9);

    final w = size.width;
    final h = size.height;

    // Bouchon
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.28, h * 0.06, w * 0.44, h * 0.14), const Radius.circular(4)),
      capPaint,
    );
    // Col
    canvas.drawRect(Rect.fromLTWH(w * 0.34, h * 0.20, w * 0.32, h * 0.07), bodyPaint);
    // Corps
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.16, h * 0.27, w * 0.68, h * 0.67), const Radius.circular(8)),
      bodyPaint,
    );
    // Croix blanche
    final cx = w * 0.50;
    final cy = h * 0.60;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: w * 0.32, height: w * 0.11), const Radius.circular(2)),
      crossPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: w * 0.11, height: w * 0.32), const Radius.circular(2)),
      crossPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Filigrane vectoriel calendrier + horloge pour la carte "À péremption < 90 jours"
class ExpiringCalendarWatermarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = const Color(0xFFFDBA74).withValues(alpha: 0.65)
      ..strokeWidth = 2.6
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final w = size.width;
    final h = size.height;

    // Cadre calendrier
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.08, h * 0.18, w * 0.72, h * 0.68), const Radius.circular(8)),
      stroke,
    );
    canvas.drawLine(Offset(w * 0.08, h * 0.36), Offset(w * 0.80, h * 0.36), stroke);
    canvas.drawLine(Offset(w * 0.28, h * 0.10), Offset(w * 0.28, h * 0.24), stroke);
    canvas.drawLine(Offset(w * 0.60, h * 0.10), Offset(w * 0.60, h * 0.24), stroke);

    // Horloge en bas à droite
    final center = Offset(w * 0.72, h * 0.74);
    final radius = w * 0.21;
    canvas.drawCircle(center, radius, Paint()..color = const Color(0xFFFFF6EB));
    canvas.drawCircle(center, radius, stroke);
    canvas.drawLine(center, Offset(center.dx, center.dy - radius * 0.52), stroke);
    canvas.drawLine(center, Offset(center.dx + radius * 0.45, center.dy + radius * 0.15), stroke);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Bouton d'action binaire compact (Entrée / Sortie) fidèle à la maquette
class DashboardQuickActionTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Gradient gradient;
  final Color shadowColor;
  final VoidCallback onTap;

  const DashboardQuickActionTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.gradient,
    required this.shadowColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.26),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(icon, color: Colors.white, size: 22),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          title,
                          maxLines: 1,
                          softWrap: false,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                            height: 1.15,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.88),
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            height: 1.15,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Fond clinique doux avec légère onde décorative en bas à droite
class ClinicalBackdropPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final wavePaint = Paint()..color = AppColors.tealPrimary.withValues(alpha: 0.08);
    final bottomWave = Path()
      ..moveTo(size.width * 0.58, size.height)
      ..quadraticBezierTo(size.width * 0.78, size.height * 0.90, size.width, size.height * 0.86)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(bottomWave, wavePaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
