import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/constants/app_colors.dart';
import '../core/database/database_service.dart';
import '../core/services/auto_backup_service.dart';
import '../core/services/firebase_trial_registry_service.dart';
import '../core/services/license_service.dart';
import '../core/services/local_wifi_sync_service.dart';
import '../core/services/medicines_catalog_service.dart';
import '../core/services/supabase_sync_service.dart';
import '../models/cabinet_auth.dart';
import 'dashboard_view.dart';
import 'widgets/cabinet_account_dialog.dart';

/// Recharge toutes les données locales isolées du cabinet qui vient de s'authentifier
Future<void> _reloadIsolatedCabinetData() async {
  await DatabaseService.instance.reloadForActiveCabinet();
  await MedicinesCatalogService.instance.reloadForActiveCabinet();
  await AutoBackupService.instance.reloadForActiveCabinet();
}

/// Écran d'accueil et d'authentification par rôle (Médecin ou Secrétaire)
class WelcomeAuthView extends StatefulWidget {
  final bool expiredSession;
  final String? initialErrorMessage;

  const WelcomeAuthView({super.key, this.expiredSession = false, this.initialErrorMessage});

  @override
  State<WelcomeAuthView> createState() => _WelcomeAuthViewState();
}

class _WelcomeAuthViewState extends State<WelcomeAuthView> with SingleTickerProviderStateMixin {
  late TabController _tabController;

  // Contrôleurs Médecin
  final _doctorNomController = TextEditingController();
  final _doctorPrenomController = TextEditingController();
  final _doctorOrderController = TextEditingController();
  final _doctorKeyController = TextEditingController();
  final _secretaryKeyController = TextEditingController();

  bool _isLoading = false;
  String? _errorMessage;
  bool _showExpiredBanner = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _showExpiredBanner = widget.expiredSession;
    _errorMessage = widget.initialErrorMessage;

    // Pré-remplir si un profil docteur a déjà été enregistré sur cet appareil
    final savedDoctor = LicenseService.instance.doctorProfile;
    if (savedDoctor != null) {
      _doctorNomController.text = savedDoctor.nom;
      _doctorPrenomController.text = savedDoctor.prenom;
      _doctorOrderController.text = savedDoctor.orderNumber;
      if (savedDoctor.licenseExpiresAt != null &&
          !savedDoctor.licenseExpiresAt!.toUtc().isAfter(DateTime.now().toUtc())) {
        _showExpiredBanner = true;
      }
      // La licence signée reste hors du stockage local.
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _doctorNomController.dispose();
    _doctorPrenomController.dispose();
    _doctorOrderController.dispose();
    _doctorKeyController.dispose();
    _secretaryKeyController.dispose();
    super.dispose();
  }

  Future<void> _handleDoctorSubmit() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final nom = _doctorNomController.text.trim();
      final prenom = _doctorPrenomController.text.trim();
      final order = _doctorOrderController.text.trim();
      final key = _doctorKeyController.text.trim();

      if (nom.isEmpty || prenom.isEmpty || order.isEmpty) {
        throw Exception('Veuillez renseigner votre Nom, Prénom et Numéro d\'Ordre.');
      }
      if (key.isEmpty) {
        throw Exception('Veuillez saisir votre clé de licence officielle (DPM2…).');
      }

      final verified = LicenseService.verifySignedDoctorLicense(
        nom: nom,
        prenom: prenom,
        orderNumber: order,
        license: key,
      );

      if (verified.syncMode == LicenseSyncMode.wifi) {
        if (kIsWeb) {
          throw StateError(
            'Cette licence est en mode Wi-Fi local uniquement : utilisez l’application Android (APK) ou Windows PC sur le Wi-Fi du cabinet.',
          );
        }
        try {
          await SupabaseSyncService.instance.disconnectAccount();
        } catch (_) {}
        await LicenseService.instance.activateAuthorizedDoctor(
          nom: nom,
          prenom: prenom,
          orderNumber: order,
          cabinetId: verified.cabinetId,
          cloudUserId: 'WIFI_${verified.cabinetId}',
          syncMode: LicenseSyncMode.wifi,
          licenseExpiresAt: verified.expiresAt,
          wifiSyncKey: verified.wifiSyncKey,
        );
        await _reloadIsolatedCabinetData();
        await LocalWifiSyncService.instance.startIfAllowed();
      } else if (verified.syncMode == LicenseSyncMode.cloud) {
        final membership = await SupabaseSyncService.instance.activateDoctorLicense(
          nom: nom,
          prenom: prenom,
          orderNumber: order,
          license: key,
        );
        await LicenseService.instance.activateAuthorizedDoctor(
          nom: nom,
          prenom: prenom,
          orderNumber: order,
          cabinetId: membership['cabinet_id'] as String,
          cloudUserId: membership['user_id'] as String,
          syncMode: LicenseSyncMode.cloud,
          licenseExpiresAt: verified.expiresAt,
          wifiSyncKey: verified.wifiSyncKey,
        );
        await _reloadIsolatedCabinetData();
        await SupabaseSyncService.instance.syncStock(actionDescription: 'Activation Médecin');
      } else {
        // Mode Mixte (Wi-Fi local + Cloud Supabase)
        String cloudUserId = 'MIXED_OFFLINE_${verified.cabinetId}';
        String cabinetId = verified.cabinetId;
        var cloudConnected = false;
        try {
          final membership = await SupabaseSyncService.instance.activateDoctorLicense(
            nom: nom,
            prenom: prenom,
            orderNumber: order,
            license: key,
          );
          cloudUserId = membership['user_id'] as String;
          cabinetId = membership['cabinet_id'] as String;
          cloudConnected = true;
        } on StateError catch (err) {
          // Si la licence ou le rattachement est explicitement refusé par le serveur, propager l'erreur
          final msg = err.message.toString();
          if (kIsWeb ||
              msg.contains('Licence invalide') ||
              msg.contains('rattacher la licence') ||
              msg.contains('Nouvelle licence')) {
            rethrow;
          }
          // Hors-ligne temporaire sur Android/Windows : autoriser l'activation locale pour le Wi-Fi du cabinet
        } catch (_) {
          if (kIsWeb) rethrow;
        }

        await LicenseService.instance.activateAuthorizedDoctor(
          nom: nom,
          prenom: prenom,
          orderNumber: order,
          cabinetId: cabinetId,
          cloudUserId: cloudUserId,
          syncMode: LicenseSyncMode.mixed,
          licenseExpiresAt: verified.expiresAt,
          wifiSyncKey: verified.wifiSyncKey,
        );
        await _reloadIsolatedCabinetData();
        if (cloudConnected) {
          await SupabaseSyncService.instance.syncStock(actionDescription: 'Activation Médecin');
        }
        await LocalWifiSyncService.instance.startIfAllowed();
      }

      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const DashboardView()),
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = e is StateError ? e.message.toString() : e.toString().replaceAll('Exception: ', '');
        setState(() => _errorMessage = msg);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleFreeTrialSubmit() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final nom = _doctorNomController.text.trim();
      final prenom = _doctorPrenomController.text.trim();
      final order = _doctorOrderController.text.trim();

      if (nom.isEmpty || prenom.isEmpty || order.isEmpty) {
        throw StateError('Veuillez renseigner votre Nom, Prénom et Numéro d’Ordre pour démarrer l’essai gratuit.');
      }

      final cabinetId = LicenseService.generateCabinetId(orderNumber: order, nom: nom);
      final localExpiry = await LicenseService.instance.getLocalTrialExpiry(cabinetId);
      if (localExpiry != null && !localExpiry.isAfter(DateTime.now().toUtc())) {
        if (mounted) setState(() => _showExpiredBanner = true);
        throw StateError(
          'Votre période gratuite de 3 mois est terminée. Envoyez une demande de nouvelle licence par SMS au ${FirebaseTrialRegistryService.editorSmsPhone}.',
        );
      }

      final reg = await FirebaseTrialRegistryService.registerOrFetchTrial(
        nom: nom,
        prenom: prenom,
        orderNumber: order,
        cabinetId: cabinetId,
      );

      final effectiveExpiry = (localExpiry != null && localExpiry.isBefore(reg.expiresAt))
          ? localExpiry
          : reg.expiresAt;

      try {
        await SupabaseSyncService.instance.disconnectAccount();
      } catch (_) {}

      await LicenseService.instance.activateFreeTrialDoctor(
        nom: nom,
        prenom: prenom,
        orderNumber: order,
        cabinetId: cabinetId,
        expiresAt: effectiveExpiry,
      );
      await _reloadIsolatedCabinetData();
      await LocalWifiSyncService.instance.startIfAllowed();

      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const DashboardView()),
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = e is StateError ? e.message.toString() : e.toString().replaceAll('Exception: ', '');
        setState(() {
          _errorMessage = msg;
          if (msg.contains('période gratuite') && msg.contains('terminée')) {
            _showExpiredBanner = true;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _sendNewLicenseSmsRequest() async {
    final saved = LicenseService.instance.doctorProfile;
    final nom = _doctorNomController.text.trim().isNotEmpty
        ? _doctorNomController.text.trim()
        : (saved?.nom ?? 'NON RENSEIGNÉ');
    final prenom = _doctorPrenomController.text.trim().isNotEmpty
        ? _doctorPrenomController.text.trim()
        : (saved?.prenom ?? '');
    final order = _doctorOrderController.text.trim().isNotEmpty
        ? _doctorOrderController.text.trim()
        : (saved?.orderNumber ?? 'NON RENSEIGNÉ');
    final cabinetId = (saved != null &&
            LicenseService.normalize(saved.nom) == LicenseService.normalize(nom) &&
            saved.orderNumber.trim() == order)
        ? saved.cabinetId
        : (nom != 'NON RENSEIGNÉ' && order != 'NON RENSEIGNÉ'
            ? LicenseService.generateCabinetId(orderNumber: order, nom: nom)
            : (saved?.cabinetId ?? 'INCONNU'));

    final launched = await FirebaseTrialRegistryService.launchRenewalSms(
      nom: nom,
      prenom: prenom,
      orderNumber: order,
      cabinetId: cabinetId,
      isExpired: true,
      expiresAt: saved?.licenseExpiresAt,
    );

    if (!launched && mounted) {
      final msg = FirebaseTrialRegistryService.buildRenewalSmsMessage(
        nom: nom,
        prenom: prenom,
        orderNumber: order,
        cabinetId: cabinetId,
        isExpired: true,
        expiresAt: saved?.licenseExpiresAt,
      );
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Demande de nouvelle licence (SMS)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Envoyez ce message par SMS au +216 53 573 117 :',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              const SizedBox(height: 8),
              SelectableText(msg, style: const TextStyle(fontSize: 12.5)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Fermer')),
            FilledButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: msg));
                Navigator.of(ctx).pop();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Message copié ! Envoyez-le au +216 53 573 117.')),
                );
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copier'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _handleSecretarySubmit({bool emailAccount = false}) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final rawSecKey = _secretaryKeyController.text.replaceAll(RegExp(r'\s+'), '');
      if (!emailAccount && rawSecKey.toUpperCase().startsWith('DPW2.')) {
        if (kIsWeb) {
          throw StateError('Une clé secrétaire Wi-Fi (DPW2) s’utilise sur l’application Android ou Windows.');
        }
        try {
          await SupabaseSyncService.instance.disconnectAccount();
        } catch (_) {}
        await LicenseService.instance.activateWifiSecretaryKey(rawSecKey);
        await _reloadIsolatedCabinetData();
        await LocalWifiSyncService.instance.startIfAllowed();
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const DashboardView()),
        );
        return;
      }

      final membership = emailAccount
          ? await CabinetAccountDialog.connect(context, role: 'secretary')
          : await SupabaseSyncService.instance.activateSecretaryKey(rawSecKey);
      if (membership == null || !mounted) return;
      await LicenseService.instance.activateAuthorizedSecretary(
        cloudUserId: membership['user_id'] as String,
        cabinetId: membership['cabinet_id'] as String,
        displayName: membership['display_name'] as String,
        syncMode: LicenseSyncMode.cloud,
      );
      await _reloadIsolatedCabinetData();
      await SupabaseSyncService.instance.syncStock(actionDescription: 'Connexion Secrétaire');
      await LocalWifiSyncService.instance.startIfAllowed();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const DashboardView()),
      );
    } catch (error) {
      await LicenseService.instance.logout();
      try {
        await SupabaseSyncService.instance.disconnectAccount();
      } catch (_) {}
      if (mounted) {
        setState(() => _errorMessage = error is StateError
            ? error.message.toString()
            : 'Impossible d’ouvrir la session secrétaire.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Logo & En-tête
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primaryBlue.withValues(alpha: 0.2),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Image.asset(
                        'assets/images/logo.png',
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) => Container(
                          color: AppColors.primaryLight,
                          child: const Icon(Icons.medication_rounded, color: AppColors.primaryBlue, size: 40),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'DocPocket Medocs',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      color: AppColors.slateDark,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Gestion d\'échantillons médicaux & synchronisation multiplateforme',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: AppColors.slateMedium),
                  ),
                  const SizedBox(height: 24),

                  // Bannière d'expiration (période gratuite ou licence arrivée à échéance)
                  if (_showExpiredBanner) ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade50,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.amber.shade400),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.timer_off_rounded, color: Colors.orange.shade800, size: 22),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Période gratuite / licence expirée',
                                  style: TextStyle(
                                    color: Colors.orange.shade900,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Vos données restent conservées en sécurité. Envoyez une demande de nouvelle licence par SMS au +216 53 573 117, puis saisissez la clé reçue ci-dessous.',
                            style: TextStyle(color: Colors.brown.shade800, fontSize: 12, height: 1.3),
                          ),
                          const SizedBox(height: 10),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.orange.shade800,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 11),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: _sendNewLicenseSmsRequest,
                            icon: const Icon(Icons.sms_rounded, size: 18),
                            label: const Text(
                              'Demander une nouvelle licence (SMS)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // Message d'erreur éventuel
                  if (_errorMessage != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline_rounded, color: Colors.red.shade700, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: TextStyle(color: Colors.red.shade900, fontSize: 13, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // Sélecteur de Rôle : Médecin ou Secrétaire
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding: const EdgeInsets.all(4),
                    child: TabBar(
                      controller: _tabController,
                      dividerColor: Colors.transparent,
                      indicatorSize: TabBarIndicatorSize.tab,
                      indicator: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(11),
                        boxShadow: AppColors.softShadow,
                      ),
                      labelColor: AppColors.primaryBlue,
                      unselectedLabelColor: AppColors.slateMedium,
                      labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                      tabs: const [
                        Tab(
                          height: 44,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.medical_services_rounded, size: 18),
                              SizedBox(width: 6),
                              Flexible(
                                child: Text('Médecin', maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ),
                        Tab(
                          height: 44,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.badge_rounded, size: 18),
                              SizedBox(width: 6),
                              Flexible(
                                child: Text('Secrétaire', maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Contenu des onglets
                  SizedBox(
                    height: 540,
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        _buildDoctorCard(),
                        _buildSecretaryCard(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDoctorCard() {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Activation Cabinet Médecin',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5, color: AppColors.slateDark),
            ),
            const SizedBox(height: 3),
            const Text(
              'Utilisez votre vrai Nom, Prénom et N° d’Ordre : vos données et sauvegardes sont liées définitivement à votre identifiant cabinet.',
              style: TextStyle(fontSize: 11.5, color: AppColors.slateMedium, height: 1.3),
            ),
            const SizedBox(height: 10),

            TextField(
              controller: _doctorNomController,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: 'Nom du Médecin *',
                hintText: 'Ex: BEN KHALIFA',
                prefixIcon: const Icon(Icons.person_rounded, size: 20),
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _doctorPrenomController,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: 'Prénom du Médecin *',
                hintText: 'Ex: Mohamed',
                prefixIcon: const Icon(Icons.person_outline_rounded, size: 20),
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _doctorOrderController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Numéro d\'Ordre des Médecins *',
                hintText: 'Ex: 12345',
                prefixIcon: const Icon(Icons.numbers_rounded, size: 20),
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 12),

            // Bouton Essai Gratuit 3 mois (Profil Wi-Fi par défaut)
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.tealPrimary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _isLoading ? null : _handleFreeTrialSubmit,
              icon: _isLoading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.wifi_tethering_rounded, size: 19),
              label: const Text(
                'Essai gratuit 3 mois (Profil Wi-Fi)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
            ),
            const SizedBox(height: 12),

            Row(
              children: [
                const Expanded(child: Divider()),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    'OU avec une clé de licence',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600, fontWeight: FontWeight.w600),
                  ),
                ),
                const Expanded(child: Divider()),
              ],
            ),
            const SizedBox(height: 10),

            TextField(
              controller: _doctorKeyController,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Clé de Licence officielle (DPM2…)',
                hintText: 'DPM2…',
                prefixIcon: const Icon(Icons.vpn_key_rounded, size: 20),
                filled: true,
                fillColor: Colors.blue.shade50.withValues(alpha: 0.5),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _isLoading ? null : _handleDoctorSubmit,
              icon: _isLoading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.lock_open_rounded, size: 19),
              label: Text(
                _isLoading ? 'Vérification...' : 'Activer avec ma clé de licence',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSecretaryCard() {
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Saisissez la clé fournie par votre médecin (Wi-Fi DPW2… ou Cloud DPS2…).',
              style: TextStyle(fontSize: 13, color: AppColors.slateMedium),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _secretaryKeyController,
              enabled: !_isLoading,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _handleSecretarySubmit(),
              decoration: const InputDecoration(
                labelText: 'Clé secrétaire',
                hintText: 'DPW2… ou DPS2-…',
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _isLoading ? null : _handleSecretarySubmit,
              icon: const Icon(Icons.login_rounded),
              label: const Text('Connexion secrétaire'),
            ),
            TextButton(
              onPressed: _isLoading ? null : () => _handleSecretarySubmit(emailAccount: true),
              child: const Text('Utiliser un compte e-mail existant'),
            ),
          ],
        ),
      ),
    );
  }
}
