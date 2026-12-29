import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import '../../core/constants/app_colors.dart';
import '../../core/database/database_service.dart';
import '../../core/services/pdf_report_service.dart';
import '../../core/services/barcode_hardware_listener.dart';
import '../../models/medicine.dart';
import '../../models/stock_alert_level.dart';
import 'stock_entry_view.dart';
import 'stock_exit_view.dart';
import 'stock_explorer_view.dart';
import 'widgets/camera_scanner_modal.dart';
import 'widgets/medicine_catalog_picker.dart';
import 'widgets/about_dialog.dart';
import 'widgets/auto_backup_dialog.dart';
import 'widgets/create_custom_medicine_dialog.dart';
import 'widgets/expiry_notifications_dialog.dart';
import 'widgets/scanner_banner_widget.dart';
import 'widgets/secretary_management_dialog.dart';
import 'widgets/cloud_sync_dialog.dart';
import 'widgets/remise_reception_dialog.dart';
import 'widgets/wifi_sync_dialog.dart';
import 'welcome_auth_view.dart';
import '../../models/cabinet_auth.dart';
import '../../core/services/auto_backup_service.dart';
import '../../core/services/expiry_notification_service.dart';
import '../../core/services/firebase_trial_registry_service.dart';
import '../../core/services/medicines_catalog_service.dart';
import '../../core/services/nfc_remise_service.dart';
import '../../core/services/license_service.dart';
import '../../core/services/local_wifi_sync_service.dart';
import '../../core/services/supabase_sync_service.dart';

/// Tableau de Bord principal de DocPocket Medocs
class DashboardView extends StatefulWidget {
  const DashboardView({super.key});

  @override
  State<DashboardView> createState() => _DashboardViewState();
}

class _DashboardViewState extends State<DashboardView> with WidgetsBindingObserver {
  List<Medicine> _allMedicines = [];
  ExpirySummary _expirySummary = const ExpirySummary(expired: [], within1Month: [], within3Months: []);
  bool _hasCheckedAutoNotification = false;

  Map<String, int> _stats = {
    'totalMedicines': 0,
    'totalBoxes': 0,
    'countExpired': 0,
    'countWarning': 0,
    'countValid': 0,
  };

  StockSortMode _explorerSort = StockSortMode.alphabetical;
  StreamSubscription<SyncStatus>? _syncSub;
  StreamSubscription<WifiSyncStatus>? _wifiSyncSub;
  StreamSubscription<void>? _accessLostSub;
  StreamSubscription<void>? _wifiAccessLostSub;
  Timer? _remoteTrialTimer;
  bool _closingCabinet = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    BarcodeHardwareListener.instance.startListening();
    BarcodeHardwareListener.instance.addListener(_onGlobalBarcodeScanned);
    _syncSub = SupabaseSyncService.instance.onSyncStatusChanged.listen((status) {
      if (status == SyncStatus.synced && mounted) {
        _loadData();
      } else if (mounted) {
        setState(() {});
      }
    });
    _wifiSyncSub = LocalWifiSyncService.instance.onSyncStatusChanged.listen((status) {
      if (status == WifiSyncStatus.synced && mounted) {
        _loadData();
      } else if (mounted) {
        setState(() {});
      }
    });
    _accessLostSub = SupabaseSyncService.instance.onSecretaryAccessLost.listen((_) {
      if (LicenseService.instance.isSecretary) unawaited(_closeCabinetSession());
    });
    _wifiAccessLostSub = LocalWifiSyncService.instance.onSecretaryAccessLost.listen((_) {
      if (LicenseService.instance.isSecretary) unawaited(_closeCabinetSession());
    });
    final licenses = LicenseService.instance;
    if (licenses.allowsWifiSync) {
      unawaited(LocalWifiSyncService.instance.startIfAllowed());
    }
    if (licenses.isSecretary && licenses.allowsCloudSync) {
      unawaited(SupabaseSyncService.instance.syncStock());
    }
    _loadData();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (await _enforceLicenseExpiration()) return;
      await _checkAutoBackupPrompt();
    });
    if (licenses.isDoctor && licenses.isTrial) {
      _remoteTrialTimer = Timer.periodic(const Duration(seconds: 45), (_) {
        unawaited(_enforceLicenseExpiration());
      });
    }
  }

  Future<bool> _enforceLicenseExpiration() async {
    String? disconnectReason;
    if (LicenseService.instance.isSessionExpired) {
      disconnectReason = 'Votre période gratuite de 3 mois est terminée.';
    } else if (LicenseService.instance.isDoctor && LicenseService.instance.isTrial) {
      final remote = await FirebaseTrialRegistryService.checkRemoteTrialStatus(
        cabinetId: LicenseService.instance.activeCabinetId,
      );
      if (remote != null) {
        if (remote.mustDisconnect) {
          disconnectReason = remote.reason;
        } else if (remote.remoteExpiry != null) {
          await LicenseService.instance.updateTrialExpiry(remote.remoteExpiry!);
        }
      }
    }

    if (disconnectReason == null) return false;
    await LocalWifiSyncService.instance.stop();
    await LicenseService.instance.logout();
    DatabaseService.instance.clearMemoryState();
    MedicinesCatalogService.instance.clearMemoryState();
    AutoBackupService.instance.clearMemoryState();
    if (!mounted) return true;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => WelcomeAuthView(
          expiredSession: true,
          initialErrorMessage: disconnectReason,
        ),
      ),
    );
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_enforceLicenseExpiration());
      final licenses = LicenseService.instance;
      if (licenses.allowsWifiSync) {
        unawaited(LocalWifiSyncService.instance.syncWithAllPeers(actionDescription: 'Reprise réseau Wi-Fi'));
      }
      if (licenses.allowsCloudSync &&
          (licenses.activeSyncMode == LicenseSyncMode.cloud || licenses.isMixedCloudAutoEnabled)) {
        unawaited(SupabaseSyncService.instance.syncStock(actionDescription: 'Reprise application'));
      }
    }
  }

  Future<void> _handleRefresh() async {
    final licenses = LicenseService.instance;
    if (licenses.allowsWifiSync) {
      await LocalWifiSyncService.instance.syncWithAllPeers(actionDescription: 'Actualisation Wi-Fi');
    }
    if (licenses.allowsCloudSync && SupabaseSyncService.instance.isConfigured) {
      await SupabaseSyncService.instance.syncStock(actionDescription: 'Actualisation manuelle');
    }
    await _loadData();
  }

  Future<void> _checkAutoBackupPrompt() async {
    await AutoBackupService.instance.init();
    if (!AutoBackupService.instance.hasPromptedForBackup && mounted) {
      await AutoBackupDialog.show(context, isFirstLaunch: true);
    }
  }

  @override
  void dispose() {
    _remoteTrialTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _syncSub?.cancel();
    _wifiSyncSub?.cancel();
    _accessLostSub?.cancel();
    _wifiAccessLostSub?.cancel();
    BarcodeHardwareListener.instance.removeListener(_onGlobalBarcodeScanned);
    BarcodeHardwareListener.instance.stopListening();
    super.dispose();
  }

  Future<void> _loadData() async {
    await MedicinesCatalogService.instance.loadCatalog();
    final allMeds = await DatabaseService.instance.getAllMedicines();
    final summary = ExpiryNotificationService.instance.computeSummary(allMeds);
    final stats = await DatabaseService.instance.getDashboardStats();

    if (mounted) {
      setState(() {
        _allMedicines = allMeds;
        _expirySummary = summary;
        _stats = stats;
      });

      // Vérification et notification automatique à l'ouverture
      if (!_hasCheckedAutoNotification) {
        _hasCheckedAutoNotification = true;
        final autoNotify = await ExpiryNotificationService.instance.isAutoNotifyEnabled();
        if (autoNotify && summary.hasAlerts) {
          await ExpiryNotificationService.instance.sendSystemNotification(allMeds);
        }
      }
    }
  }

  void _openStockExplorer({
    StockSortMode? sortMode,
    StockAlertLevel? alertFilter,
  }) {
    final targetSort = sortMode ?? _explorerSort;
    if (sortMode != null && mounted) {
      setState(() => _explorerSort = sortMode);
    }
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => StockExplorerView(
              initialSort: targetSort,
              initialAlertFilter: alertFilter,
            ),
          ),
        )
        .then((_) => _loadData());
  }

  void _onGlobalBarcodeScanned(String rawBarcode) {
    if (!mounted) return;
    if (NfcRemiseService.isLaboPocketRemise(rawBarcode)) {
      RemiseReceptionDialog.show(context, rawBarcode, sourceLabel: 'QR Code').then((ok) {
        if (ok == true) _loadData();
      });
      return;
    }
    // Si la douchette scanne depuis l'écran principal, ouvrir la sélection rapide
    _showQuickScanDialog(rawBarcode);
  }

  void _showQuickScanDialog(String barcode) {
    if (NfcRemiseService.isLaboPocketRemise(barcode)) {
      RemiseReceptionDialog.show(context, barcode, sourceLabel: 'QR Code').then((ok) {
        if (ok == true) _loadData();
      });
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.barcode_reader, color: AppColors.primaryBlue),
            SizedBox(width: 8),
            Text('Code scanné'),
          ],
        ),
        content: Text('Code détecté : $barcode\nQue souhaitez-vous effectuer ?'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => StockEntryView(initialBarcode: barcode)),
              ).then((_) => _loadData());
            },
            child: const Text('Entrée Réception'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primaryDark),
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const StockExitView()),
              ).then((_) => _loadData());
            },
            child: const Text('Sortie Patient (FEFO)'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportBackupJson() async {
    try {
      final jsonStr = await DatabaseService.instance.exportBackupJson();
      if (!mounted) return;
      final date = DateTime.now().toIso8601String().replaceAll(':', '-');
      final filename = 'docpocket_export_$date.json';
      final savedFile = await FilePicker.saveFile(
        fileName: filename,
        bytes: Uint8List.fromList(utf8.encode(jsonStr)),
        mimeType: 'application/json',
        dialogTitle: 'Enregistrer la sauvegarde DocPocket',
      );

      if (!mounted || (!kIsWeb && savedFile == null)) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(kIsWeb
              ? 'Téléchargement demandé. Vérifiez les téléchargements : $filename'
              : 'Fichier enregistré : $filename'),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Impossible d’enregistrer le fichier JSON.')),
      );
    }
  }

  Future<void> _importBackupJson() async {
    if (!LicenseService.instance.isDoctor) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Action réservée exclusivement au Médecin titulaire.'),
            backgroundColor: AppColors.alertExpired,
          ),
        );
      }
      return;
    }

    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );

      if (files.isNotEmpty) {
        final bytes = await files.first.readAsBytes();
        final content = utf8.decode(bytes);

        if (content.isNotEmpty) {
          await DatabaseService.instance.importBackupJson(content, replace: true);
          await _loadData();
          if (SupabaseSyncService.instance.isConfigured) {
            await SupabaseSyncService.instance.syncStock(
              actionDescription: 'Restauration sauvegarde JSON par le Médecin',
            );
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Sauvegarde restaurée avec succès !'),
                backgroundColor: AppColors.alertValid,
              ),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur import: $e'), backgroundColor: AppColors.alertExpired),
        );
      }
    }
  }

  Future<void> _exportCsv() async {
    final csvContent = await DatabaseService.instance.exportInventoryCsv();
    if (!mounted) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Export Inventaire CSV'),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Données au format CSV (tableur Excel / LibreOffice) :'),
              const SizedBox(height: 10),
              Container(
                height: 200,
                padding: const EdgeInsets.all(8),
                color: Colors.grey.shade100,
                child: SingleChildScrollView(
                  child: SelectableText(csvContent, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Fermer')),
        ],
      ),
    );
  }

  void _showDoctorLicenseDialog() {
    final doc = LicenseService.instance.doctorProfile;
    if (doc == null) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.vpn_key_rounded, color: AppColors.primaryBlue),
            SizedBox(width: 10),
            Text('Ma Clé de Licence'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Médecin : ${doc.fullName}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            const SizedBox(height: 4),
            Text('Numéro d\'Ordre : ${doc.orderNumber}', style: const TextStyle(color: AppColors.slateMedium, fontSize: 13)),
            Text('Cabinet ID : ${doc.cabinetId}', style: const TextStyle(color: AppColors.slateMedium, fontSize: 13)),
            Text('Synchronisation : ${doc.syncMode.label}', style: const TextStyle(color: AppColors.primaryBlue, fontSize: 13, fontWeight: FontWeight.w600)),
            if (doc.isTrial)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  'Statut : Essai GRATUIT 3 mois (${LicenseService.instance.remainingLicenseDays ?? 0} j restants)',
                  style: TextStyle(color: Colors.orange.shade800, fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
            if (doc.licenseExpiresAt != null)
              Text(
                'Expiration : ${doc.licenseExpiresAt!.toLocal().toIso8601String().split("T").first}',
                style: const TextStyle(color: AppColors.slateMedium, fontSize: 12.5),
              ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.of(ctx).pop();
              _showRenewSubscriptionDialog();
            },
            icon: const Icon(Icons.sms_rounded, size: 16),
            label: const Text('Renouveler (SMS)'),
          ),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Fermer')),
        ],
      ),
    );
  }

  Future<void> _showRenewSubscriptionDialog() async {
    final doc = LicenseService.instance.doctorProfile;
    if (doc == null) return;
    final smsPreview = FirebaseTrialRegistryService.buildRenewalSmsMessage(
      nom: doc.nom,
      prenom: doc.prenom,
      orderNumber: doc.orderNumber,
      cabinetId: doc.cabinetId,
      isExpired: LicenseService.instance.isSessionExpired,
      expiresAt: doc.licenseExpiresAt,
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.sms_rounded, color: AppColors.primaryBlue),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Renouveler abonnement',
                style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Envoyez votre demande par SMS au +216 53 573 117. Vous serez recontacté rapidement pour valider votre abonnement.',
              style: TextStyle(fontSize: 12.5, color: AppColors.slateMedium, height: 1.35),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.slateLight),
              ),
              child: SelectableText(smsPreview, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Fermer')),
          OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: smsPreview));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Message copié ! Numéro : +216 53 573 117')),
              );
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copier'),
          ),
          FilledButton.icon(
            onPressed: () async {
              Navigator.of(ctx).pop();
              final ok = await FirebaseTrialRegistryService.launchRenewalSms(
                nom: doc.nom,
                prenom: doc.prenom,
                orderNumber: doc.orderNumber,
                cabinetId: doc.cabinetId,
                isExpired: LicenseService.instance.isSessionExpired,
                expiresAt: doc.licenseExpiresAt,
              );
              if (!ok && mounted) {
                Clipboard.setData(ClipboardData(text: smsPreview));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Application SMS indisponible ici. Message copié (à envoyer au +216 53 573 117).'),
                  ),
                );
              }
            },
            icon: const Icon(Icons.send_rounded, size: 16),
            label: const Text('Envoyer SMS'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleLogout() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text('Souhaitez-vous fermer la session active ? Vos stocks restent conservés et synchronisés.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annuler')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Déconnexion'),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) await _closeCabinetSession();
  }

  Future<void> _closeCabinetSession() async {
    if (_closingCabinet || !mounted) return;
    setState(() => _closingCabinet = true);
    await LocalWifiSyncService.instance.stop();
    final sync = SupabaseSyncService.instance;
    await sync.finishSyncBeforeLogout();
    try {
      await sync.disconnectAccount();
    } catch (_) {
      // La session locale doit être verrouillée même si le serveur est indisponible.
    }
    await LicenseService.instance.logout();
    DatabaseService.instance.clearMemoryState();
    MedicinesCatalogService.instance.clearMemoryState();
    AutoBackupService.instance.clearMemoryState();
    sync.resetSyncState();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const WelcomeAuthView()),
      (_) => false,
    );
  }

  Future<void> _openSyncCenter() async {
    final licenses = LicenseService.instance;
    if (!licenses.allowsCloudSync) {
      await WifiSyncDialog.show(context);
      if (mounted) await _loadData();
      return;
    }
    if (licenses.activeSyncMode == LicenseSyncMode.mixed) {
      await WifiSyncDialog.show(context);
      if (mounted) await _loadData();
      return;
    }
    await _showCloudSync();
  }

  Color _syncActionColor() {
    final licenses = LicenseService.instance;
    if (licenses.allowsWifiSync) {
      final ws = LocalWifiSyncService.instance.status;
      if (ws == WifiSyncStatus.synced) return AppColors.alertValid;
      if (ws == WifiSyncStatus.syncing) return Colors.orange.shade700;
    }
    if (licenses.allowsCloudSync) {
      final cs = SupabaseSyncService.instance.status;
      if (cs == SyncStatus.synced) return AppColors.alertValid;
      if (cs == SyncStatus.syncing) return Colors.orange.shade700;
    }
    return AppColors.slateDark;
  }

  Future<void> _showCloudSync() async {
    final licenses = LicenseService.instance;
    if (!licenses.allowsCloudSync) {
      await WifiSyncDialog.show(context);
      if (mounted) await _loadData();
      return;
    }
    final sync = SupabaseSyncService.instance;
    if (licenses.isDoctor) {
      final cabinetId = licenses.activeCabinetId;
      Map<String, dynamic>? membership;
      try {
        membership = await sync.activeMembership();
      } catch (_) {}
      if (!mounted) return;
      if (membership?['role'] != 'doctor' || membership?['cabinet_id'] != cabinetId) {
        final reconnect = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Activer la licence signée'),
            content: const Text('Reconnectez-vous avec votre nouvelle licence pour synchroniser ce cabinet.'),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annuler')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Se reconnecter')),
            ],
          ),
        );
        if (reconnect == true && mounted) await _closeCabinetSession();
        return;
      }
    }
    if (!mounted) return;
    await CloudSyncDialog.show(context);
    if (mounted) await _loadData();
  }

  @override
  Widget build(BuildContext context) {
    if (_closingCabinet) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0.5,
        shadowColor: Colors.black.withValues(alpha: 0.08),
        leadingWidth: 44,
        leading: Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Center(
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFE2E8F0), width: 1),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: ClipOval(
                child: Image.asset(
                  'assets/images/logo.png',
                  width: 36,
                  height: 36,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => const Icon(
                    Icons.medication_liquid_rounded,
                    color: AppColors.primaryBlue,
                    size: 24,
                  ),
                ),
              ),
            ),
          ),
        ),
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: const Text(
                'DocPocket Médocs',
                style: TextStyle(
                  color: AppColors.slateDark,
                  fontWeight: FontWeight.w800,
                  fontSize: 15.5,
                  letterSpacing: -0.3,
                ),
                maxLines: 1,
                softWrap: false,
              ),
            ),
            const SizedBox(height: 1),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                LicenseService.instance.userDisplayName,
                style: const TextStyle(
                  color: Color(0xFF1D5CE5),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                softWrap: false,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            visualDensity: const VisualDensity(horizontal: -2, vertical: -2),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            icon: Icon(
              LicenseService.instance.activeSyncMode == LicenseSyncMode.cloud
                  ? Icons.cloud_sync_rounded
                  : Icons.wifi_tethering_rounded,
              color: _syncActionColor(),
              size: 21,
            ),
            tooltip: LicenseService.instance.activeSyncMode == LicenseSyncMode.cloud
                ? 'Supabase Cloud : ${SupabaseSyncService.instance.lastSyncMessage}'
                : (LicenseService.instance.activeSyncMode == LicenseSyncMode.wifi
                    ? 'Wi-Fi Cabinet : ${LocalWifiSyncService.instance.lastMessage}'
                    : 'Wi-Fi : ${LocalWifiSyncService.instance.lastMessage} | Cloud : ${SupabaseSyncService.instance.lastSyncMessage}'),
            onPressed: _openSyncCenter,
          ),
          IconButton(
            visualDensity: const VisualDensity(horizontal: -2, vertical: -2),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            icon: Badge(
              isLabelVisible: _expirySummary.hasAlerts,
              label: Text('${_expirySummary.totalCount}'),
              backgroundColor: _expirySummary.expired.isNotEmpty ? AppColors.alertExpired : Colors.orange.shade800,
              child: const Icon(Icons.notifications_outlined, color: AppColors.slateDark, size: 21),
            ),
            tooltip: 'Alertes péremptions (${_expirySummary.totalCount})',
            onPressed: () {
              ExpiryNotificationsDialog.show(
                context,
                medicines: _allMedicines,
                onDataChanged: _loadData,
              );
            },
          ),
          Container(
            margin: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
            decoration: BoxDecoration(
              color: AppColors.primaryLight,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.primaryAccent.withValues(alpha: 0.35)),
            ),
            child: IconButton(
              icon: const Icon(Icons.qr_code_scanner_rounded, color: AppColors.primaryDark, size: 19),
              tooltip: 'Scanner caméra',
              visualDensity: const VisualDensity(horizontal: -2, vertical: -2),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: () async {
                final code = await CameraScannerModal.show(context);
                if (code != null && mounted) {
                  _showQuickScanDialog(code);
                }
              },
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, color: AppColors.slateDark, size: 21),
            tooltip: 'Menu & Outils',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 32),
            onSelected: (val) {
              switch (val) {
                case 'secretary':
                  SecretaryManagementDialog.show(context);
                  break;
                case 'wifi_sync':
                  WifiSyncDialog.show(context).then((_) => _loadData());
                  break;
                case 'cloud_sync':
                  _showCloudSync();
                  break;
                case 'license_key':
                  _showDoctorLicenseDialog();
                  break;
                case 'renew_subscription':
                  _showRenewSubscriptionDialog();
                  break;
                case 'logout':
                  _handleLogout();
                  break;
                case 'expiry_alerts':
                  ExpiryNotificationsDialog.show(
                    context,
                    medicines: _allMedicines,
                    onDataChanged: _loadData,
                  );
                  break;
                case 'about':
                  AboutDocPocketDialog.show(context);
                  break;
                case 'auto_backup':
                  AutoBackupDialog.show(context, isFirstLaunch: false).then((_) => _loadData());
                  break;
                case 'pdf_inventory':
                  PdfReportService.printInventoryReport(_allMedicines);
                  break;
                case 'pdf_alerts':
                  PdfReportService.printAlertsReport(_allMedicines);
                  break;
                case 'receive_nfc_qr':
                  RemiseReceiveHubDialog.show(context).then((ok) {
                    if (ok == true) _loadData();
                  });
                  break;
                case 'catalog':
                  MedicineCatalogPickerDialog.show(context);
                  break;
                case 'custom_med':
                  CreateCustomMedicineDialog.show(context);
                  break;
                case 'export_json':
                  _exportBackupJson();
                  break;
                case 'import_json':
                  if (LicenseService.instance.isDoctor) {
                    _importBackupJson();
                  }
                  break;
                case 'export_csv':
                  _exportCsv();
                  break;
                case 'clear_stock':
                  if (LicenseService.instance.isDoctor) {
                    _confirmClearStock();
                  }
                  break;
              }
            },
            itemBuilder: (ctx) => [
              if (LicenseService.instance.isDoctor)
                _menuItem('secretary', Icons.badge_rounded, AppColors.primaryBlue, 'Gestion Accès Secrétaire'),
              if (LicenseService.instance.allowsWifiSync)
                _menuItem(
                  'wifi_sync',
                  Icons.wifi_tethering_rounded,
                  AppColors.tealPrimary,
                  LicenseService.instance.activeSyncMode == LicenseSyncMode.mixed
                      ? 'Synchronisation Wi-Fi & Cloud'
                      : 'Synchronisation Wi-Fi Locale',
                ),
              if (LicenseService.instance.allowsCloudSync)
                _menuItem('cloud_sync', Icons.cloud_sync_rounded, AppColors.primaryBlue, 'Synchronisation Cloud'),
              if (LicenseService.instance.isDoctor)
                _menuItem('license_key', Icons.vpn_key_rounded, AppColors.primaryDark, 'Ma Clé de Licence'),
              if (LicenseService.instance.isDoctor)
                _menuItem(
                  'renew_subscription',
                  Icons.sms_rounded,
                  Colors.orange.shade800,
                  LicenseService.instance.isTrial
                      ? 'Renouveler abonnement (${LicenseService.instance.remainingLicenseDays ?? 0} j)'
                      : 'Renouveler abonnement (SMS)',
                ),
              const PopupMenuDivider(),
              _menuItem(
                'expiry_alerts',
                Icons.notifications_active_rounded,
                _expirySummary.hasAlerts ? Colors.orange.shade800 : AppColors.primaryBlue,
                'Alertes Péremptions (${_expirySummary.totalCount})',
              ),
              _menuItem('about', Icons.info_outline_rounded, AppColors.primaryBlue, 'À propos & Mises à jour (APK)'),
              _menuItem('auto_backup', Icons.security_rounded, AppColors.alertValid, 'Sauvegardes automatiques (5 max)'),
              const PopupMenuDivider(),
              _menuItem('pdf_inventory', Icons.picture_as_pdf_rounded, AppColors.primaryBlue, 'Imprimer Rapport de Stock (PDF)'),
              _menuItem('pdf_alerts', Icons.warning_amber_rounded, AppColors.alertExpired, 'Imprimer Alertes Péremptions (PDF)'),
              _menuItem('receive_nfc_qr', Icons.nfc_rounded, AppColors.primaryBlue, 'Recevoir Délégué (NFC / QR)'),
              _menuItem('catalog', Icons.menu_book_rounded, AppColors.primaryDark, 'Dictionnaire Médicaments (5 063)'),
              _menuItem('custom_med', Icons.playlist_add_rounded, AppColors.primaryBlue, 'Ajouter médicament hors base'),
              const PopupMenuDivider(),
              _menuItem('export_csv', Icons.table_chart_rounded, Colors.teal, 'Exporter Inventaire (CSV)'),
              _menuItem('export_json', Icons.save_rounded, AppColors.slateMedium, 'Sauvegarder les données (JSON)'),
              if (LicenseService.instance.isDoctor) ...[
                _menuItem('import_json', Icons.file_upload_rounded, AppColors.slateMedium, 'Restaurer une sauvegarde (JSON)'),
                const PopupMenuDivider(),
                _menuItem(
                  'clear_stock',
                  Icons.delete_sweep_rounded,
                  AppColors.alertExpired,
                  'Vider le stock (remise à zéro)',
                  textColor: AppColors.alertExpired,
                ),
              ],
              const PopupMenuDivider(),
              _menuItem(
                'logout',
                Icons.logout_rounded,
                Colors.red,
                'Déconnexion / Changer de rôle',
                textColor: Colors.red,
              ),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: ClinicalBackdropPainter()),
            ),
          ),
          RefreshIndicator(
            onRefresh: _handleRefresh,
            color: AppColors.primaryBlue,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. Bannière principale "Scanner rapidement"
                      ScannerBannerCard(
                        onTap: () async {
                          final code = await CameraScannerModal.show(context);
                          if (code != null && mounted) {
                            _showQuickScanDialog(code);
                          }
                        },
                      ),
                      const SizedBox(height: 12),

                      // 2. Boutons Entrée stock & Sortie stock
                      Row(
                        children: [
                          Expanded(
                            child: DashboardQuickActionTile(
                              title: 'Entrée stock',
                              subtitle: 'Réception de boîtes',
                              icon: Icons.add_box_rounded,
                              gradient: const LinearGradient(
                                colors: [Color(0xFF216CEB), Color(0xFF1050C8)],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              shadowColor: const Color(0xFF155CE0),
                              onTap: () {
                                Navigator.of(context)
                                    .push(MaterialPageRoute(builder: (_) => const StockEntryView()))
                                    .then((_) => _loadData());
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: DashboardQuickActionTile(
                              title: 'Sortie stock',
                              subtitle: 'Délivrance patients',
                              icon: Icons.exit_to_app_rounded,
                              gradient: const LinearGradient(
                                colors: [Color(0xFF0B8E67), Color(0xFF04714F)],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              shadowColor: const Color(0xFF05875E),
                              onTap: () {
                                Navigator.of(context)
                                    .push(MaterialPageRoute(builder: (_) => const StockExitView()))
                                    .then((_) => _loadData());
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.primaryDark,
                          side: BorderSide(color: AppColors.primaryBlue.withValues(alpha: 0.3)),
                          backgroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        onPressed: () {
                          RemiseReceiveHubDialog.show(context).then((ok) {
                            if (ok == true) _loadData();
                          });
                        },
                        icon: const Icon(Icons.nfc_rounded, color: AppColors.primaryBlue, size: 20),
                        label: const Text(
                          'Recevoir Délégué (NFC / QR)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // 3. Carte "Explorer le stock"
                      _buildExploreStockCard(),
                      const SizedBox(height: 18),

                      // 4. Section "Gestion des péremptions"
                      _buildExpiryManagementSection(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _menuItem(
    String value,
    IconData icon,
    Color iconColor,
    String label, {
    Color? textColor,
  }) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon, color: iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textColor != null ? TextStyle(color: textColor) : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExploreStockCard() {
    final totalRefs = _allMedicines.length;
    final totalBoxes = _stats['totalBoxes'] ?? 0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE7EEF8)),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => _openStockExplorer(),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEDF4FF),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: const Icon(
                      Icons.widgets_rounded,
                      color: Color(0xFF1D5CE5),
                      size: 23,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Explorer le stock',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.slateDark,
                            letterSpacing: -0.2,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Trier les médicaments rapidement',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.slateMedium,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: Color(0xFF1D5CE5),
                    size: 24,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _buildSortOptionChip(
                  label: 'A-Z',
                  icon: Icons.sort_by_alpha_rounded,
                  selected: _explorerSort == StockSortMode.alphabetical,
                  onTap: () => _openStockExplorer(sortMode: StockSortMode.alphabetical),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildSortOptionChip(
                  label: 'Péremption',
                  icon: Icons.calendar_today_outlined,
                  selected: _explorerSort == StockSortMode.expiry,
                  onTap: () => _openStockExplorer(sortMode: StockSortMode.expiry),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildSortOptionChip(
                  label: 'Laboratoire',
                  icon: Icons.science_outlined,
                  selected: _explorerSort == StockSortMode.laboratory,
                  onTap: () => _openStockExplorer(sortMode: StockSortMode.laboratory),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Material(
            color: const Color(0xFFF3F6FC),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: () => _openStockExplorer(),
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.storefront_outlined, size: 17, color: Color(0xFF1D5CE5)),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '$totalRefs ',
                                    style: const TextStyle(
                                      color: Color(0xFF1D5CE5),
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                    ),
                                  ),
                                  TextSpan(
                                    text: 'référence${totalRefs > 1 ? "s" : ""}',
                                    style: const TextStyle(
                                      color: Color(0xFF334155),
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 20,
                      color: const Color(0xFFD9E3F0),
                    ),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.inventory_2_outlined, size: 17, color: Color(0xFF059669)),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '$totalBoxes ',
                                    style: const TextStyle(
                                      color: Color(0xFF1D5CE5),
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                    ),
                                  ),
                                  TextSpan(
                                    text: 'boîte${totalBoxes > 1 ? "s" : ""}',
                                    style: const TextStyle(
                                      color: Color(0xFF334155),
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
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
        ],
      ),
    );
  }

  Widget _buildSortOptionChip({
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? const Color(0xFFEAF2FF) : Colors.white,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected ? const Color(0xFF93C5FD) : const Color(0xFFE2E8F0),
              width: selected ? 1.2 : 1.0,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14.5,
                color: selected ? const Color(0xFF1D5CE5) : AppColors.slateMedium,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: selected ? const Color(0xFF1E3A8A) : AppColors.slateDark,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExpiryManagementSection() {
    final expiredCount = _stats['countExpired'] ?? 0;
    final warningCount = _stats['countWarning'] ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Row(
          children: [
            Icon(Icons.calendar_month_outlined, color: Color(0xFF1D4ED8), size: 22),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Gestion des péremptions',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.slateDark,
                  letterSpacing: -0.2,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildExpiryKpiCard(
                title: 'Périmés',
                count: expiredCount,
                backgroundColor: const Color(0xFFFEF1F2),
                borderColor: const Color(0xFFFCE1E4),
                accentColor: const Color(0xFFDC2626),
                icon: Icons.error_rounded,
                watermark: CustomPaint(
                  size: const Size(48, 56),
                  painter: ExpiredBottleWatermarkPainter(),
                ),
                onTap: () => _openStockExplorer(
                  sortMode: StockSortMode.expiry,
                  alertFilter: StockAlertLevel.expired,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildExpiryKpiCard(
                title: 'À péremption\n< 90 jours',
                count: warningCount,
                backgroundColor: const Color(0xFFFFF6EB),
                borderColor: const Color(0xFFFDE6C9),
                accentColor: const Color(0xFFEA580C),
                icon: Icons.notifications_active_rounded,
                watermark: CustomPaint(
                  size: const Size(52, 52),
                  painter: ExpiringCalendarWatermarkPainter(),
                ),
                onTap: () => _openStockExplorer(
                  sortMode: StockSortMode.expiry,
                  alertFilter: StockAlertLevel.warning,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          height: 50,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF216CEB), Color(0xFF0E4FCF)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(25),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF155CE0).withValues(alpha: 0.28),
                blurRadius: 12,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(25),
            child: InkWell(
              borderRadius: BorderRadius.circular(25),
              onTap: () {
                ExpiryNotificationsDialog.show(
                  context,
                  medicines: _allMedicines,
                  onDataChanged: _loadData,
                );
              },
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Gérer',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.1,
                    ),
                  ),
                  SizedBox(width: 8),
                  Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 20),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildExpiryKpiCard({
    required String title,
    required int count,
    required Color backgroundColor,
    required Color borderColor,
    required Color accentColor,
    required IconData icon,
    required Widget watermark,
    required VoidCallback onTap,
  }) {
    return Container(
      height: 118,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: borderColor),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Stack(
            children: [
              Positioned(
                right: 10,
                bottom: 8,
                child: watermark,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 12, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(icon, color: accentColor, size: 19),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AppColors.slateDark,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 26),
                      child: Text(
                        '$count',
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 27,
                          fontWeight: FontWeight.w800,
                          color: accentColor,
                          height: 1.0,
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
    );
  }

  Future<void> _confirmClearStock() async {
    if (!LicenseService.instance.isDoctor) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Action réservée exclusivement au Médecin titulaire.'),
            backgroundColor: AppColors.alertExpired,
          ),
        );
      }
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.alertExpired),
            SizedBox(width: 8),
            Text('Vider tout le stock ?'),
          ],
        ),
        content: const Text(
          'Cette action efface définitivement tous les échantillons et mouvements enregistrés. Le stock repartira à zéro.\n\nÊtes-vous sûr de vouloir continuer ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.alertExpired),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Oui, vider le stock', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      await DatabaseService.instance.clearAllStock();
      await _loadData();
      if (SupabaseSyncService.instance.isConfigured) {
        await SupabaseSyncService.instance.syncStock(
          actionDescription: 'Remise à zéro du stock par le Médecin',
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Le stock a été réinitialisé à zéro.'),
            backgroundColor: AppColors.primaryBlue,
          ),
        );
      }
    }
  }
}
