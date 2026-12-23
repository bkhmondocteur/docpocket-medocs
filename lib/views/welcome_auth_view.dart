import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../core/constants/app_colors.dart';
import '../core/database/database_service.dart';
import '../core/services/auto_backup_service.dart';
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
  const WelcomeAuthView({super.key});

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

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);

    // Pré-remplir si un profil docteur a déjà été enregistré sur cet appareil
    final savedDoctor = LicenseService.instance.doctorProfile;
    if (savedDoctor != null) {
      _doctorNomController.text = savedDoctor.nom;
      _doctorPrenomController.text = savedDoctor.prenom;
      _doctorOrderController.text = savedDoctor.orderNumber;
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
                    height: 460,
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
      child: Padding(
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
              'Renseignez votre identité et la clé de licence délivrée par l\'éditeur :',
              style: TextStyle(fontSize: 12, color: AppColors.slateMedium),
            ),
            const SizedBox(height: 12),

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
            const SizedBox(height: 8),
            TextField(
              controller: _doctorKeyController,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Clé de Licence officielle *',
                hintText: 'DPM2…',
                prefixIcon: const Icon(Icons.vpn_key_rounded, size: 20),
                filled: true,
                fillColor: Colors.blue.shade50.withValues(alpha: 0.5),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),

            const Spacer(),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _isLoading ? null : _handleDoctorSubmit,
              icon: _isLoading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.lock_open_rounded),
              label: Text(
                _isLoading ? 'Vérification...' : 'Activer et Déverrouiller le Cabinet',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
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
