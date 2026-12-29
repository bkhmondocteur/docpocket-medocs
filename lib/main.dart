import 'dart:async';
import 'package:flutter/material.dart';
import 'core/constants/app_colors.dart';
import 'core/database/database_service.dart';
import 'core/services/auto_backup_service.dart';
import 'core/services/firebase_trial_registry_service.dart';
import 'core/services/license_service.dart';
import 'core/services/local_wifi_sync_service.dart';
import 'core/services/medicines_catalog_service.dart';
import 'core/services/supabase_sync_service.dart';
import 'models/cabinet_auth.dart';
import 'views/dashboard_view.dart';
import 'views/welcome_auth_view.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var startedWithExpiredSession = false;

  try {
    final licenses = LicenseService.instance;
    final sync = SupabaseSyncService.instance;
    await licenses.init();
    await sync.init();
    if (licenses.isAuthenticated && licenses.isSessionExpired) {
      startedWithExpiredSession = true;
      await LocalWifiSyncService.instance.stop();
      await licenses.logout();
      DatabaseService.instance.clearMemoryState();
      MedicinesCatalogService.instance.clearMemoryState();
      AutoBackupService.instance.clearMemoryState();
    }
    if (licenses.isSecretary &&
        licenses.activeSyncMode == LicenseSyncMode.cloud &&
        !(licenses.currentSession?.secretary?.id.startsWith('WSEC_') ?? false)) {
      Map<String, dynamic>? membership;
      try {
        membership = await sync.activeMembership();
      } catch (_) {}
      if (membership?['role'] != 'secretary' ||
          membership?['cabinet_id'] != licenses.activeCabinetId ||
          membership?['user_id'] != licenses.currentSession?.cloudUserId) {
        await licenses.logout();
        await sync.disconnectAccount();
      }
    }
    await DatabaseService.instance.init();

    // Démarrage de la synchronisation selon le mode de licence
    if (licenses.isAuthenticated) {
      if (licenses.isDoctor && licenses.isTrial && licenses.doctorProfile != null) {
        final doc = licenses.doctorProfile!;
        unawaited(
          FirebaseTrialRegistryService.ensureTrialRegisteredIfNeeded(
            nom: doc.nom,
            prenom: doc.prenom,
            orderNumber: doc.orderNumber,
            cabinetId: doc.cabinetId,
            expiresAt: doc.licenseExpiresAt,
          ),
        );
      }
      if (licenses.allowsWifiSync) {
        await LocalWifiSyncService.instance.startIfAllowed();
      }
      if (licenses.allowsCloudSync &&
          (licenses.activeSyncMode == LicenseSyncMode.cloud || licenses.isMixedCloudAutoEnabled)) {
        try {
          await SupabaseSyncService.instance
              .syncStock(actionDescription: 'Démarrage application')
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
    }
  } catch (e) {
    debugPrint('Init services warning: $e');
  }

  runApp(DocPocketMedocsApp(expiredSession: startedWithExpiredSession));
}

class DocPocketMedocsApp extends StatelessWidget {
  final bool expiredSession;

  const DocPocketMedocsApp({super.key, this.expiredSession = false});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DocPocket Medocs',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: AppColors.background,
        colorScheme: ColorScheme.fromSeed(
          seedColor: AppColors.primaryBlue,
          primary: AppColors.primaryBlue,
          secondary: AppColors.tealPrimary,
          surface: Colors.white,
          surfaceTint: Colors.transparent,
        ),
        fontFamily: 'Plus Jakarta Sans',
        fontFamilyFallback: const ['-apple-system', 'Segoe UI', 'Roboto', 'sans-serif'],
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          elevation: 0,
          scrolledUnderElevation: 0,
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          foregroundColor: AppColors.slateDark,
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xFFE6ECF5), width: 1),
          ),
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 8,
          insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            elevation: 0,
            backgroundColor: AppColors.primaryBlue,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13.5,
              letterSpacing: -0.1,
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.primaryBlue,
            side: const BorderSide(color: AppColors.slateLight, width: 1.3),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13.5,
              letterSpacing: -0.1,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: AppColors.primaryBlue,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
          ),
        ),
        dividerTheme: const DividerThemeData(
          color: Color(0xFFE8EEF5),
          thickness: 1,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFFF8FAFC),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: AppColors.slateLight),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: AppColors.slateLight),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: AppColors.primaryBlue, width: 1.8),
          ),
          labelStyle: const TextStyle(color: AppColors.slateMedium, fontSize: 13.5),
          hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13.5),
        ),
      ),
      home: LicenseService.instance.isAuthenticated
          ? const DashboardView()
          : WelcomeAuthView(expiredSession: expiredSession),
    );
  }
}
