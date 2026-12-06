import 'package:flutter/material.dart';

/// Palette clinique moderne et raffinée pour DocPocket Medocs
class AppColors {
  // Bleus & Indigo médicaux modernes (type Doctolib / MedTech Pro)
  static const Color primaryBlue = Color(0xFF1D4ED8);       // Bleu saphir clinique principal
  static const Color primaryDark = Color(0xFF1E3A8A);       // Bleu nuit profond
  static const Color primaryLight = Color(0xFFEFF6FF);      // Bleu glacier très doux
  static const Color primaryAccent = Color(0xFF0EA5E9);     // Cyan médical lumineux

  // Accent médical émeraude / sarcelle
  static const Color tealPrimary = Color(0xFF0D9488);
  static const Color tealLight = Color(0xFFF0FDFA);

  // Ardoises & surfaces épurées
  static const Color slateDark = Color(0xFF0F172A);         // Encre ardoise nette
  static const Color slateMedium = Color(0xFF64748B);       // Gris neutre moderne
  static const Color slateLight = Color(0xFFE2E8F0);        // Bordures très fines
  static const Color background = Color(0xFFF3F6FB);        // Fond clinique lumineux
  static const Color cardSurface = Colors.white;

  // Badges d'alertes sémantiques doux & contrastés
  // 1. Rouge : Produit périmé
  static const Color alertExpired = Color(0xFFDC2626);
  static const Color alertExpiredLight = Color(0xFFFEF2F2);

  // 2. Ambre : Péremption proche (moins de 90 jours)
  static const Color alertWarning = Color(0xFFD97706);
  static const Color alertWarningLight = Color(0xFFFFFBEB);

  // 3. Émeraude : Produit valide (> 90 jours)
  static const Color alertValid = Color(0xFF059669);
  static const Color alertValidLight = Color(0xFFECFDF5);

  // Dégradés professionnels
  static const LinearGradient entryGradient = LinearGradient(
    colors: [Color(0xFF2563EB), Color(0xFF1D4ED8)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient exitGradient = LinearGradient(
    colors: [Color(0xFF0F766E), Color(0xFF0D9488)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient headerGradient = LinearGradient(
    colors: [Color(0xFF1E3A8A), Color(0xFF1D4ED8)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  // Ombres portées subtiles
  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: const Color(0xFF0F172A).withValues(alpha: 0.045),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];

  static List<BoxShadow> get cardShadow => [
        BoxShadow(
          color: const Color(0xFF0F172A).withValues(alpha: 0.06),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];
}
