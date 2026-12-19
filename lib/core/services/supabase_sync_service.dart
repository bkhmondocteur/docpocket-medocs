import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../models/cabinet_auth.dart';
import '../database/database_service.dart';
import 'license_service.dart';

enum SyncStatus {
  idle,
  syncing,
  synced,
  offline,
  error,
}

/// Service de Synchronisation Cloud en Temps Réel avec Supabase
/// Garantit que le stock du cabinet est synchronisé instantanément
/// entre le Médecin et la Secrétaire sur Android, PC Windows, Mac, Linux et Web PWA.
class SupabaseSyncService {
  static final SupabaseSyncService instance = SupabaseSyncService._internal();
  SupabaseSyncService._internal();

  static const String _prefKeySupabaseUrl = 'docpocket_supabase_url_v1';
  static const String _prefKeySupabaseAnonKey = 'docpocket_supabase_anon_key_v1';
  static const String _prefKeyAutoSync = 'docpocket_supabase_autosync_v1';

  // Configuration cloud Supabase par défaut (liée à votre projet officiel)
  static const String defaultSupabaseUrl = 'https://zigfpxuphdcqnvasxdci.supabase.co';
  static const String defaultSupabaseAnonKey =
      'sb_publishable_7CSykS4ypLNhmEFTdAf6bw_8iaJeeG_';

  String _supabaseUrl = '';
  String _supabaseAnonKey = '';
  bool _isAutoSyncEnabled = true;
  bool _isInitialized = false;
  SyncStatus _status = SyncStatus.idle;
  String _lastSyncMessage = 'En attente';
  DateTime? _lastSyncTime;

  SyncStatus get status => _status;
  String get lastSyncMessage => _lastSyncMessage;
  DateTime? get lastSyncTime => _lastSyncTime;
  String get supabaseUrl => _supabaseUrl;
  String get supabaseAnonKey => _supabaseAnonKey;
  bool get isConfigured => _supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty;
  bool get isAutoSyncEnabled => _isAutoSyncEnabled;

  final _syncStatusController = StreamController<SyncStatus>.broadcast();
  Stream<SyncStatus> get onSyncStatusChanged => _syncStatusController.stream;

  /// Initialise le service Supabase avec la configuration officielle immuable
  Future<void> init() async {
    if (_isInitialized) return;

    // Configuration cloud Supabase officielle et immuable
    _supabaseUrl = defaultSupabaseUrl;
    _supabaseAnonKey = defaultSupabaseAnonKey;
    _isAutoSyncEnabled = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKeySupabaseUrl, _supabaseUrl);
      await prefs.setString(_prefKeySupabaseAnonKey, _supabaseAnonKey);
      await prefs.setBool(_prefKeyAutoSync, true);
    } catch (_) {}

    try {
      final supabase = await Supabase.initialize(
        url: _supabaseUrl,
        publishableKey: _supabaseAnonKey,
      );
      _client = supabase.client;
    } catch (_) {
      // Le stock local du médecin reste accessible si le SDK ne démarre pas.
    }

    _isInitialized = true;
    startAutoSyncTimer();
  }

  SupabaseClient? _client;
  final _secretaryAccessLost = StreamController<void>.broadcast();
  Stream<void> get onSecretaryAccessLost => _secretaryAccessLost.stream;

  Future<SupabaseClient> _requireClient() async {
    await init();
    final client = _client;
    if (client == null) {
      throw StateError('Connexion à Supabase indisponible.');
    }
    return client;
  }

  Future<Map<String, dynamic>?> activeMembership() async {
    final client = await _requireClient();
    final user = client.auth.currentUser;
    if (user == null) return null;
    final membership = await client
        .from('cabinet_memberships')
        .select('user_id, cabinet_id, role, display_name')
        .eq('user_id', user.id)
        .maybeSingle()
        .timeout(const Duration(seconds: 10));
    return client.auth.currentUser?.id == user.id ? membership : null;
  }

  Future<Map<String, dynamic>> activateDoctorLicense({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String license,
  }) async {
    if (!license.startsWith('DPM2.')) {
      throw StateError('Demandez une nouvelle licence signée à l’éditeur.');
    }
    final client = await _requireClient();
    try {
      final response = await client.functions.invoke('activate-doctor', body: {
        'nom': nom,
        'prenom': prenom,
        'order_number': orderNumber,
        'license': license,
      }).timeout(const Duration(seconds: 20));
      final data = response.data as Map<String, dynamic>;
      await client.auth.setSession(data['refresh_token'] as String);
      try {
        final membership = await activeMembership();
        if (membership == null ||
            membership['role'] != 'doctor' ||
            membership['cabinet_id'] != data['cabinet_id']) {
          throw StateError('Impossible de vérifier le rattachement du cabinet.');
        }
        return membership;
      } catch (_) {
        await disconnectAccount();
        rethrow;
      }
    } on FunctionException catch (error) {
      if (error.status == 403) {
        throw StateError('Licence invalide, expirée ou associée à une autre identité.');
      }
      if (error.status == 409) {
        throw StateError('Contactez l’éditeur pour rattacher la licence à votre cabinet existant.');
      }
      throw StateError('Le service d’activation est temporairement indisponible.');
    }
  }

  Future<Map<String, dynamic>> connectAccount({
    required String email,
    required String password,
    required String role,
    String? cabinetId,
  }) async {
    final client = await _requireClient();
    await client.auth.signInWithPassword(email: email.trim(), password: password)
        .timeout(const Duration(seconds: 15));
    try {
      final membership = await activeMembership();
      if (membership == null ||
          membership['role'] != role ||
          (cabinetId != null && membership['cabinet_id'] != cabinetId)) {
        throw StateError('Ce compte ne dispose pas encore de l’accès requis à ce cabinet.');
      }
      return membership;
    } catch (_) {
      await disconnectAccount();
      rethrow;
    }
  }

  Future<String> issueSecretaryKey(String name) async {
    final client = await _requireClient();
    try {
      final response = await client.functions.invoke('secretary-access', body: {
        'action': 'issue',
        'name': name.trim(),
      }).timeout(const Duration(seconds: 25));
      return (response.data as Map<String, dynamic>)['key'] as String;
    } on FunctionException catch (error) {
      if (error.status == 403) {
        throw StateError('Une licence médecin active est requise.');
      }
      throw StateError('La génération de la clé est indisponible.');
    }
  }

  Future<Map<String, dynamic>> activateSecretaryKey(String key) async {
    if (!RegExp(r'^DPS2-[0-9a-f]{64}$').hasMatch(key)) {
      throw StateError('Demandez au médecin une clé secrétaire au format DPS2.');
    }
    final client = await _requireClient();
    try {
      final response = await client.functions.invoke('secretary-access', body: {
        'action': 'login',
        'key': key,
      }).timeout(const Duration(seconds: 20));
      final data = response.data as Map<String, dynamic>;
      final auth = await client.auth.setSession(data['refresh_token'] as String);
      final membership = await activeMembership();
      if (membership == null || membership['role'] != 'secretary' ||
          membership['user_id'] != auth.user?.id ||
          membership['cabinet_id'] != data['cabinet_id']) {
        throw StateError('Cette clé ne donne plus accès au cabinet.');
      }
      return membership;
    } on FunctionException catch (error) {
      if (error.status == 403) throw StateError('Clé secrétaire invalide ou révoquée.');
      throw StateError('Le service de connexion est temporairement indisponible.');
    }
  }

  Future<void> registerAccount(String email, String password) async {
    final client = await _requireClient();
    final response = await client.auth.signUp(
      email: email.trim(),
      password: password,
      emailRedirectTo: 'https://bkhmondocteur.github.io/docpocket-medocs/',
    ).timeout(const Duration(seconds: 15));
    if (response.session != null) await disconnectAccount();
  }

  Future<void> disconnectAccount() async {
    final client = _client;
    if (client?.auth.currentSession != null) {
      await client!.auth.signOut(scope: SignOutScope.local)
          .timeout(const Duration(seconds: 8));
    }
  }

  Future<List<Map<String, dynamic>>> listSecretaries() async {
    final client = await _requireClient();
    final rows = await client.rpc('list_cabinet_secretaries')
        .timeout(const Duration(seconds: 10)) as List<dynamic>;
    return rows.cast<Map<String, dynamic>>();
  }

  Future<void> grantSecretary(String email, String name) async {
    final client = await _requireClient();
    await client.rpc('grant_cabinet_secretary', params: {
      'p_email': email.trim(),
      'p_name': name.trim(),
    }).timeout(const Duration(seconds: 10));
  }

  Future<void> revokeSecretary(String userId) async {
    final client = await _requireClient();
    await client.rpc('revoke_cabinet_secretary', params: {
      'p_user_id': userId,
    }).timeout(const Duration(seconds: 10));
  }

  Timer? _autoSyncTimer;
  Future<bool>? _pendingStockSync;
  bool _sessionClosing = false;

  /// Lance la synchronisation périodique automatique en arrière-plan (toutes les 15 secondes)
  void startAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      final licenses = LicenseService.instance;
      final allowAutoCloud = licenses.allowsCloudSync &&
          (licenses.activeSyncMode == LicenseSyncMode.cloud || licenses.isMixedCloudAutoEnabled);
      if (isConfigured &&
          licenses.isAuthenticated &&
          allowAutoCloud &&
          _status != SyncStatus.syncing) {
        syncStock(actionDescription: 'Synchronisation automatique temps réel');
      }
    });
  }

  /// Arrête la synchronisation périodique automatique
  void stopAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
  }

  void _setStatus(SyncStatus newStatus, String message) {
    _status = newStatus;
    _lastSyncMessage = message;
    if (newStatus == SyncStatus.synced) {
      _lastSyncTime = DateTime.now();
    }
    _syncStatusController.add(newStatus);
  }

  /// Attend la fin de la synchronisation avant de vider le stock en mémoire.
  Future<void> finishSyncBeforeLogout() async {
    _sessionClosing = true;
    await _pendingStockSync;
  }

  /// Réinitialise la synchronisation après fermeture de la session.
  void resetSyncState() {
    _sessionClosing = false;
    _setStatus(SyncStatus.idle, 'En attente de connexion');
    _lastSyncTime = null;
  }

  /// Synchronise le stock du cabinet :
  /// 1. Télécharge et fusionne les dernières modifications distantes
  /// 2. Pousse l'état unifié local vers Supabase
  Future<bool> syncStock({String? actionDescription}) async {
    if (_sessionClosing) return false;
    final pending = _pendingStockSync;
    if (pending != null) return pending;

    final sync = _syncStock(actionDescription: actionDescription);
    _pendingStockSync = sync;
    try {
      return await sync;
    } finally {
      _pendingStockSync = null;
    }
  }

  Future<bool> _syncStock({String? actionDescription}) async {
    final client = _client;
    final licenses = LicenseService.instance;
    final localSession = licenses.currentSession;
    final account = client?.auth.currentUser;
    if (localSession != null && !licenses.allowsCloudSync) {
      _setStatus(SyncStatus.idle, 'Licence en mode Wi-Fi local uniquement');
      return false;
    }
    if (client == null || localSession == null || account == null) {
      if (localSession?.isSecretary == true) _secretaryAccessLost.add(null);
      _setStatus(SyncStatus.idle, 'Connectez un compte Supabase pour synchroniser le stock');
      return false;
    }

    final cabinetId = localSession.cabinetId;
    final expectedRole = localSession.isDoctor ? 'doctor' : 'secretary';
    bool sessionChanged() => _sessionClosing ||
        !identical(localSession, licenses.currentSession) ||
        client.auth.currentUser?.id != account.id;

    _setStatus(SyncStatus.syncing, 'Synchronisation en cours...');
    try {
      final membership = await activeMembership();
      if (sessionChanged()) return false;
      if (membership == null ||
          membership['cabinet_id'] != cabinetId ||
          membership['role'] != expectedRole ||
          (localSession.isSecretary && localSession.cloudUserId != account.id)) {
        _setStatus(SyncStatus.error, 'Ce compte n’a plus accès au cabinet');
        if (localSession.isSecretary) _secretaryAccessLost.add(null);
        return false;
      }

      final remote = await client
          .from('cabinet_stock')
          .select('stock_json, updated_at, last_action')
          .eq('cabinet_id', cabinetId)
          .maybeSingle()
          .timeout(const Duration(seconds: 10));
      if (sessionChanged()) return false;
      final remoteStock = remote?['stock_json'];
      if (remoteStock is String && remoteStock.isNotEmpty) {
        await DatabaseService.instance.mergeRemoteStockJson(
          remoteStock,
          remoteAction: remote?['last_action'] as String?,
        );
      }

      if (sessionChanged()) return false;
      final localJson = await DatabaseService.instance.exportBackupJson();
      if (sessionChanged()) return false;
      final payload = {
        'stock_json': localJson,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'updated_by': localSession.displayName,
        'last_action': actionDescription ?? 'Mise à jour du stock',
      };

      if (remote == null) {
        await client.from('cabinet_stock').insert({
          ...payload,
          'cabinet_id': cabinetId,
        }).timeout(const Duration(seconds: 10));
      } else {
        final written = await client
            .from('cabinet_stock')
            .update(payload)
            .eq('cabinet_id', cabinetId)
            .eq('updated_at', remote['updated_at'] as String)
            .select('cabinet_id')
            .maybeSingle()
            .timeout(const Duration(seconds: 10));
        if (written == null) {
          _setStatus(SyncStatus.idle, 'Une modification distante sera relue à la prochaine synchronisation');
          return false;
        }
      }

      if (sessionChanged()) return false;
      _setStatus(SyncStatus.synced, 'Stock synchronisé avec le cabinet');
      return true;
    } on PostgrestException catch (error) {
      if (sessionChanged()) return false;
      if (error.code == '42501' && localSession.isSecretary) {
        _secretaryAccessLost.add(null);
      }
      _setStatus(SyncStatus.error, 'Accès distant refusé ou stock modifié. Le stock local est conservé.');
      return false;
    } catch (_) {
      if (sessionChanged()) return false;
      _setStatus(SyncStatus.offline, 'Stock distant indisponible. Le stock local est conservé.');
      if (localSession.isSecretary) _secretaryAccessLost.add(null);
      return false;
    }
  }

  /// Génère le script SQL complet pour créer les tables dans Supabase
  static String getSupabaseSetupSql() {
    return '''
-- ========================================================
-- SCRIPT DE CRÉATION DES TABLES SUPABASE POUR DOCPOCKET MEDOCS
-- À copier-coller dans Supabase > SQL Editor > Run
-- ========================================================

-- 1. Table de synchronisation du Stock de chaque Cabinet
CREATE TABLE IF NOT EXISTS public.cabinet_stock (
    cabinet_id TEXT PRIMARY KEY,
    stock_json TEXT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_by TEXT,
    last_action TEXT
);

-- 2. Table des Délégations Secrétaires
CREATE TABLE IF NOT EXISTS public.cabinet_delegations (
    id TEXT PRIMARY KEY,
    cabinet_id TEXT NOT NULL,
    secretary_name TEXT NOT NULL,
    access_code TEXT NOT NULL UNIQUE,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 3. Fermer les accès API tant que les autorisations par cabinet ne sont pas déployées.
ALTER TABLE public.cabinet_stock ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cabinet_delegations ENABLE ROW LEVEL SECURITY;
-- Appliquer ensuite supabase/cabinet_access.sql pour les comptes du cabinet.

-- Index pour des recherches ultra-rapides du code secrétaire et du cabinet
CREATE INDEX IF NOT EXISTS idx_cabinet_delegations_code ON public.cabinet_delegations(access_code);
CREATE INDEX IF NOT EXISTS idx_cabinet_stock_updated ON public.cabinet_stock(updated_at DESC);
''';
  }
}
