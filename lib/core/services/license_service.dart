import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../models/cabinet_auth.dart';
import '../security/ed25519_verifier.dart';

/// Données vérifiées extraites d'une licence médecin signée DPM2
class VerifiedDoctorLicense {
  final String nom;
  final String prenom;
  final String orderNumber;
  final String cabinetId;
  final LicenseSyncMode syncMode;
  final DateTime expiresAt;
  final String wifiSyncKey;

  const VerifiedDoctorLicense({
    required this.nom,
    required this.prenom,
    required this.orderNumber,
    required this.cabinetId,
    required this.syncMode,
    required this.expiresAt,
    required this.wifiSyncKey,
  });
}

/// Service de génération des licences médicales et de gestion des délégations secrétaires
class LicenseService {
  static final LicenseService instance = LicenseService._internal();
  LicenseService._internal();

  static const String _prefKeySession = 'docpocket_cabinet_session_v1';
  static const String _prefKeyDoctorProfile = 'docpocket_doctor_profile_v1';
  static const String _prefKeyDelegations = 'docpocket_secretary_delegations_v1';
  static const String _prefKeyWifiKeyPrefix = 'docpocket_wifi_sync_key_v1_';
  static const String _prefKeyRevokedWifiSecPrefix = 'docpocket_revoked_wifi_sec_v1_';
  static const String _prefKeyMixedCloudAutoPrefix = 'docpocket_mixed_cloud_auto_v1_';
  static const String _prefKeyTrialExpiryPrefix = 'docpocket_trial_expiry_v1_';

  /// Clé publique officielle Ed25519 (SPKI Base64URL) correspondant à issuer-ed25519.pem
  static const String officialLicensePublicKeySpki =
      'MCowBQYDK2VwAyEA7iLkxpZ9QRnwdaAYjAJD1Ge4AMjrU77wcL9nTTUK844';

  static const String _licenseSalt = 'DOCPOCKET_MEDOCS_TUNISIE_2026_SECURE_SALT';

  CabinetSession? _currentSession;
  DoctorProfile? _savedDoctorProfile;
  final List<SecretaryDelegation> _delegations = [];
  String? _activeWifiSyncKey;
  final Set<String> _revokedWifiSecretaryIds = {};
  bool _mixedCloudAutoSync = false;
  bool _initialized = false;

  CabinetSession? get currentSession => _currentSession;
  bool get isAuthenticated => _currentSession != null;
  bool get isDoctor => _currentSession?.isDoctor ?? false;
  bool get isSecretary => _currentSession?.isSecretary ?? false;
  String get activeCabinetId => _currentSession?.cabinetId ?? 'CAB_DEFAULT';
  String get userDisplayName => _currentSession?.displayName ?? 'Utilisateur';
  DoctorProfile? get doctorProfile => _savedDoctorProfile;
  LicenseSyncMode get activeSyncMode => _currentSession?.syncMode ?? LicenseSyncMode.cloud;
  bool get isTrial => _currentSession?.isTrial ?? false;
  DateTime? get licenseExpiresAt => _currentSession?.licenseExpiresAt;
  bool get isSessionExpired => _currentSession?.isExpired ?? false;
  int? get remainingLicenseDays => _currentSession?.remainingDays;
  bool get allowsWifiSync => isAuthenticated && activeSyncMode.allowsWifi;
  bool get allowsCloudSync => isAuthenticated && activeSyncMode.allowsCloud;
  bool get isMixedCloudAutoEnabled => _mixedCloudAutoSync;
  String? get activeWifiSyncKey => _activeWifiSyncKey;
  Set<String> get revokedWifiSecretaryIds => Set.unmodifiable(_revokedWifiSecretaryIds);
  List<SecretaryDelegation> get delegations =>
      List.unmodifiable(_delegations.where((d) => d.cabinetId == activeCabinetId));
  List<SecretaryDelegation> get wifiDelegations => List.unmodifiable(
        _delegations.where(
          (d) => d.cabinetId == activeCabinetId && d.id.startsWith('WSEC_'),
        ),
      );
  int get activeWifiSecretaryCount => wifiDelegations.where((d) => d.isActive).length;
  int? get maxActiveSecretaries => isTrial ? 1 : null;

  /// Identifiant sûr pour cloisonner le stockage local (SharedPreferences et fichiers disque)
  String get scopedStorageId {
    if (!isAuthenticated) return 'NONE';
    final cab = activeCabinetId.trim();
    if (cab.isEmpty || cab == 'CAB_DEFAULT' || cab == 'CAB_DELEGATED') {
      return 'NONE';
    }
    return cab.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  }

  /// Initialise le service et restaure la session active
  Future<void> init() async {
    if (_initialized) return;

    final prefs = await SharedPreferences.getInstance();

    // 1. Charger le profil docteur mémorisé
    final doctorJson = prefs.getString(_prefKeyDoctorProfile);
    if (doctorJson != null && doctorJson.isNotEmpty) {
      try {
        _savedDoctorProfile = DoctorProfile.fromJson(doctorJson);
      } catch (e) {
        debugPrint('[LicenseService] Erreur parsing doctor profile : $e');
      }
    }

    // 2. Charger les délégations secrétaires mémorisées
    final delegationsJson = prefs.getString(_prefKeyDelegations);
    if (delegationsJson != null && delegationsJson.isNotEmpty) {
      try {
        final list = json.decode(delegationsJson) as List<dynamic>;
        _delegations.clear();
        for (final item in list) {
          _delegations.add(SecretaryDelegation.fromMap(item as Map<String, dynamic>));
        }
      } catch (e) {
        debugPrint('[LicenseService] Erreur parsing delegations : $e');
      }
    }

    // 3. Charger la session active
    final sessionJson = prefs.getString(_prefKeySession);
    if (sessionJson != null && sessionJson.isNotEmpty) {
      try {
        _currentSession = CabinetSession.fromJson(sessionJson);
      } catch (e) {
        debugPrint('[LicenseService] Erreur parsing session : $e');
      }
    }

    await _loadScopedSecurityPrefs(prefs);
    _initialized = true;
  }

  Future<void> _loadScopedSecurityPrefs(SharedPreferences prefs) async {
    _activeWifiSyncKey = null;
    _revokedWifiSecretaryIds.clear();
    _mixedCloudAutoSync = false;

    final scope = scopedStorageId;
    if (scope == 'NONE') return;

    _activeWifiSyncKey = prefs.getString('$_prefKeyWifiKeyPrefix$scope');
    _mixedCloudAutoSync = prefs.getBool('$_prefKeyMixedCloudAutoPrefix$scope') ?? false;
    final revokedJson = prefs.getString('$_prefKeyRevokedWifiSecPrefix$scope');
    if (revokedJson != null && revokedJson.isNotEmpty) {
      try {
        final list = json.decode(revokedJson) as List<dynamic>;
        _revokedWifiSecretaryIds.addAll(list.map((e) => e.toString()));
      } catch (_) {}
    }
  }

  static String _base64UrlNoPad(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _decodeBase64Url(String value) {
    final clean = value.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(clean)) {
      throw const FormatException('Encodage base64url invalide');
    }
    return base64Url.decode(base64Url.normalize(clean));
  }

  /// Dérive la clé symétrique Wi-Fi locale propre au cabinet à partir de la signature Ed25519 du médecin
  static String deriveCabinetWifiKey(String cabinetId, String signaturePart) {
    return sha256
        .convert(utf8.encode('docpocket:wifi-cabinet:v1:$cabinetId:$signaturePart'))
        .toString();
  }

  /// Dérive une clé Wi-Fi locale unique et étanche pour un cabinet en essai gratuit 3 mois
  static String deriveTrialWifiKey({
    required String cabinetId,
    required String orderNumber,
    required String nom,
  }) {
    final cleanNom = normalize(nom);
    final cleanOrder = orderNumber.trim();
    return sha256
        .convert(utf8.encode('docpocket:wifi-trial:v1:$cabinetId:$cleanOrder:$cleanNom:$_licenseSalt'))
        .toString();
  }

  /// Lit l'échéance locale d'un essai gratuit déjà activé sur cet appareil pour ce cabinet
  Future<DateTime?> getLocalTrialExpiry(String cabinetId) async {
    final safeScope = cabinetId.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (safeScope.isEmpty) return null;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_prefKeyTrialExpiryPrefix$safeScope');
    return raw != null ? DateTime.tryParse(raw)?.toUtc() : null;
  }

  /// Active une session Médecin gratuite (3 mois, profil Wi-Fi uniquement, max 1 secrétaire, cabinet isolé)
  Future<CabinetSession> activateFreeTrialDoctor({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String cabinetId,
    required DateTime expiresAt,
  }) async {
    final now = DateTime.now();
    final utcExpiry = expiresAt.toUtc();
    if (!utcExpiry.isAfter(now.toUtc())) {
      throw StateError(
        'Votre période gratuite de 3 mois est terminée. Envoyez une demande de nouvelle licence par SMS.',
      );
    }

    final wifiKey = deriveTrialWifiKey(
      cabinetId: cabinetId,
      orderNumber: orderNumber,
      nom: nom,
    );
    final profile = DoctorProfile(
      nom: normalize(nom),
      prenom: prenom.trim(),
      orderNumber: orderNumber.trim(),
      licenseKey: 'GRATUIT-$cabinetId',
      cabinetId: cabinetId,
      syncMode: LicenseSyncMode.wifi,
      licenseExpiresAt: utcExpiry,
      isTrial: true,
      activatedAt: now,
    );
    final session = CabinetSession(
      role: UserRole.doctor,
      cabinetId: cabinetId,
      displayName: profile.fullName,
      cloudUserId: 'TRIAL_$cabinetId',
      doctor: profile,
      syncMode: LicenseSyncMode.wifi,
      licenseExpiresAt: utcExpiry,
      isTrial: true,
      loggedAt: now,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeyDoctorProfile, profile.toJson());
    await prefs.setString(_prefKeySession, session.toJson());
    _savedDoctorProfile = profile;
    _currentSession = session;

    final scope = scopedStorageId;
    if (scope != 'NONE') {
      await prefs.setString('$_prefKeyWifiKeyPrefix$scope', wifiKey);
      await prefs.setString('$_prefKeyTrialExpiryPrefix$scope', utcExpiry.toIso8601String());
    }
    await _loadScopedSecurityPrefs(prefs);
    return session;
  }

  /// Vérifie hors-ligne une licence médecin signée DPM2 et extrait ses droits (wifi / cloud / mixed)
  static VerifiedDoctorLicense verifySignedDoctorLicense({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String license,
    String? spkiPublicKeyOverride,
    DateTime? now,
  }) {
    final token = license.trim();
    if (token.isEmpty || token.length > 2048) {
      throw StateError('Format de clé de licence invalide.');
    }
    final parts = token.split('.');
    if (parts.length != 3 || parts[0] != 'DPM2' || parts[1].isEmpty || parts[2].isEmpty) {
      throw StateError('Demandez une licence signée au format DPM2.');
    }

    final Uint8List pubKey32;
    final Uint8List sigBytes;
    final Map<String, dynamic> claims;
    try {
      pubKey32 = Ed25519Verifier.decodeSpkiPublicKey(
        spkiPublicKeyOverride ?? officialLicensePublicKeySpki,
      );
      sigBytes = _decodeBase64Url(parts[2]);
      final claimsBytes = _decodeBase64Url(parts[1]);
      claims = json.decode(utf8.decode(claimsBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw StateError('Licence illisible ou corrompue.');
    }

    final signedBody = Uint8List.fromList(utf8.encode('${parts[0]}.${parts[1]}'));
    if (!Ed25519Verifier.verify(
      message: signedBody,
      signature: sigBytes,
      publicKey32: pubKey32,
    )) {
      throw StateError('Signature cryptographique de la licence invalide.');
    }

    final expSeconds = claims['exp'];
    final cabinetId = claims['cabinet_id']?.toString() ?? '';
    final claimNom = normalize(claims['nom']?.toString() ?? '');
    final claimPrenom = normalize(claims['prenom']?.toString() ?? '');
    final claimOrdre = normalize(claims['ordre']?.toString() ?? '');
    final rawMode = claims['sync_mode']?.toString();

    if (expSeconds is! int ||
        !RegExp(r'^CAB-[A-Za-z0-9_-]+$').hasMatch(cabinetId) ||
        claimNom.isEmpty ||
        claimPrenom.isEmpty ||
        claimOrdre.isEmpty) {
      throw StateError('Contenu de la licence invalide.');
    }

    if (rawMode != null && rawMode != 'wifi' && rawMode != 'cloud' && rawMode != 'mixed') {
      throw StateError('Mode de synchronisation non reconnu dans la licence.');
    }

    final currentTime = now ?? DateTime.now();
    final expiresAt = DateTime.fromMillisecondsSinceEpoch(expSeconds * 1000, isUtc: true);
    if (!expiresAt.isAfter(currentTime.toUtc())) {
      throw StateError('Cette licence a expiré. Demandez un renouvellement à l’éditeur.');
    }

    if (normalize(nom) != claimNom ||
        normalize(prenom) != claimPrenom ||
        normalize(orderNumber) != claimOrdre) {
      throw StateError('Cette licence ne correspond pas à votre Nom, Prénom ou N° d’Ordre.');
    }

    final syncMode = LicenseSyncMode.fromWire(rawMode);
    final wifiKey = deriveCabinetWifiKey(cabinetId, parts[2]);

    return VerifiedDoctorLicense(
      nom: claimNom,
      prenom: claimPrenom,
      orderNumber: claimOrdre,
      cabinetId: cabinetId,
      syncMode: syncMode,
      expiresAt: expiresAt,
      wifiSyncKey: wifiKey,
    );
  }

  /// Normalise une chaîne (majuscules, suppression espaces superflus)
  static String normalize(String text) {
    return text.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Génère une clé de licence officielle à partir du Nom, Prénom et Numéro d'Ordre
  /// Format : DOC-XXXX-YYYY-ZZZZ-WWWW
  static String generateLicenseKey({
    required String nom,
    required String prenom,
    required String orderNumber,
  }) {
    final cleanNom = normalize(nom);
    final cleanPrenom = normalize(prenom);
    final cleanOrder = orderNumber.trim();

    final raw = '$cleanNom|$cleanPrenom|$cleanOrder|$_licenseSalt';
    final digest = sha256.convert(utf8.encode(raw)).toString().toUpperCase();

    final b1 = digest.substring(0, 4);
    final b2 = digest.substring(4, 8);
    final b3 = digest.substring(8, 12);
    final b4 = digest.substring(12, 16);

    return 'DOC-$b1-$b2-$b3-$b4';
  }

  /// Génère un identifiant unique de cabinet médical
  static String generateCabinetId({
    required String orderNumber,
    required String nom,
  }) {
    final cleanNom = normalize(nom);
    final cleanOrder = orderNumber.trim();
    final raw = '$cleanOrder|$cleanNom|$_licenseSalt';
    final digest = sha256.convert(utf8.encode(raw)).toString().toUpperCase();
    return 'CAB-${cleanOrder.padLeft(5, '0')}-${digest.substring(0, 6)}';
  }

  /// Active le cabinet pour le médecin titulaire
  /// Vérifie la clé de licence officielle fournie par l'éditeur contre l'identité du médecin et active le cabinet
  Future<CabinetSession> verifyAndActivateDoctor({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String licenseKey,
  }) async {
    final cleanNom = nom.trim().toUpperCase();
    final cleanPrenom = prenom.trim();
    final cleanOrder = orderNumber.trim();
    final cleanKey = licenseKey.trim().toUpperCase();

    if (!isValidLicenseKeyFormat(cleanKey)) {
      throw Exception('Format de clé de licence invalide. Format attendu : DOC-XXXX-YYYY-ZZZZ-WWWW');
    }

    // Calcul de la clé cryptographique attendue (même formule secrète que dans le Keygen éditeur)
    final expectedKey = generateLicenseKey(
      nom: cleanNom,
      prenom: cleanPrenom,
      orderNumber: cleanOrder,
    );

    if (cleanKey != expectedKey) {
      throw Exception(
        'Clé de licence invalide pour ces informations médicales.\n'
        'Vérifiez l\'exactitude de votre Nom, Prénom et N° d\'Ordre, ou contactez l\'éditeur pour obtenir votre clé d\'activation.',
      );
    }

    final cabinetId = generateCabinetId(
      orderNumber: cleanOrder,
      nom: cleanNom,
    );

    final profile = DoctorProfile(
      nom: cleanNom,
      prenom: cleanPrenom,
      orderNumber: cleanOrder,
      licenseKey: cleanKey,
      cabinetId: cabinetId,
      activatedAt: DateTime.now(),
    );

    final session = CabinetSession(
      role: UserRole.doctor,
      cabinetId: cabinetId,
      displayName: profile.fullName,
      doctor: profile,
      loggedAt: DateTime.now(),
    );

    _savedDoctorProfile = profile;
    _currentSession = session;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeyDoctorProfile, profile.toJson());
    await prefs.setString(_prefKeySession, session.toJson());

    return session;
  }

  /// Déverrouillage direct avec une clé de licence existante
  Future<CabinetSession?> activateWithExistingLicenseKey(String licenseKey) async {
    final cleanKey = licenseKey.trim().toUpperCase();
    if (!isValidLicenseKeyFormat(cleanKey)) {
      return null;
    }

    // Si on a le profil docteur sauvegardé avec cette clé
    if (_savedDoctorProfile != null && _savedDoctorProfile!.licenseKey == cleanKey) {
      final session = CabinetSession(
        role: UserRole.doctor,
        cabinetId: _savedDoctorProfile!.cabinetId,
        displayName: _savedDoctorProfile!.fullName,
        doctor: _savedDoctorProfile,
        loggedAt: DateTime.now(),
      );
      _currentSession = session;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKeySession, session.toJson());
      return session;
    }

    // Sinon, clé valide autonome
    final hashPart = cleanKey.replaceAll('DOC-', '').replaceAll('-', '');
    final fallbackCabinetId = 'CAB-${hashPart.substring(0, 8)}';

    final profile = DoctorProfile(
      nom: 'MÉDECIN',
      prenom: 'TITULAIRE',
      orderNumber: 'ORDRE',
      licenseKey: cleanKey,
      cabinetId: fallbackCabinetId,
      activatedAt: DateTime.now(),
    );

    final session = CabinetSession(
      role: UserRole.doctor,
      cabinetId: fallbackCabinetId,
      displayName: 'Dr. (Licence $cleanKey)',
      doctor: profile,
      loggedAt: DateTime.now(),
    );

    _savedDoctorProfile = profile;
    _currentSession = session;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeyDoctorProfile, profile.toJson());
    await prefs.setString(_prefKeySession, session.toJson());

    return session;
  }

  /// Vérifie le format d'une clé de licence (DOC-XXXX-XXXX-XXXX-XXXX)
  static bool isValidLicenseKeyFormat(String key) {
    final reg = RegExp(r'^DOC-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$');
    return reg.hasMatch(key.trim().toUpperCase());
  }

  /// Génère un code d'accès pour la secrétaire (ex: SEC-4891-2048)
  Future<SecretaryDelegation> createSecretaryDelegation({
    required String secretaryName,
  }) async {
    final cleanName = normalize(secretaryName);
    final cabId = activeCabinetId;

    final now = DateTime.now();
    final raw = '$cabId|$cleanName|${now.millisecondsSinceEpoch}|$_licenseSalt';
    final digest = sha256.convert(utf8.encode(raw)).toString().toUpperCase();

    final codePart1 = digest.substring(0, 4);
    final codePart2 = digest.substring(4, 8);
    final accessCode = 'SEC-$codePart1-$codePart2';

    final delegation = SecretaryDelegation(
      id: 'DEL_${now.millisecondsSinceEpoch}',
      cabinetId: cabId,
      secretaryName: cleanName,
      accessCode: accessCode,
      isActive: true,
      createdAt: now,
    );

    _delegations.add(delegation);
    await _saveDelegations();

    return delegation;
  }

  /// Connexion de la secrétaire avec son code d'accès
  Future<CabinetSession?> activateSecretary({
    required String secretaryName,
    required String accessCode,
    String? cabinetId,
  }) async {
    final cleanCode = accessCode.trim().toUpperCase();
    final cleanName = normalize(secretaryName);

    // 1. Chercher dans les délégations locales (en priorité pour le cabinet vérifié)
    SecretaryDelegation? found;
    for (final del in _delegations) {
      if (del.accessCode == cleanCode && del.isActive) {
        if (cabinetId == null || del.cabinetId == cabinetId) {
          found = del;
          break;
        }
      }
    }

    // 2. Exiger un cabinet explicitement lié à ce code (distant Supabase ou délégation locale exacte)
    final resolvedCabinetId = cabinetId ?? found?.cabinetId;
    if (resolvedCabinetId == null || resolvedCabinetId.isEmpty) {
      debugPrint('[LicenseService] Aucun cabinet associé à ce code de délégation.');
      return null;
    }

    final docName = (_savedDoctorProfile != null && _savedDoctorProfile!.cabinetId == resolvedCabinetId)
        ? _savedDoctorProfile!.fullName
        : 'Dr. Titulaire';

    final delegation = found ??
        SecretaryDelegation(
          id: 'DEL_REMOTE_${DateTime.now().millisecondsSinceEpoch}',
          cabinetId: resolvedCabinetId,
          secretaryName: cleanName,
          accessCode: cleanCode,
          isActive: true,
          createdAt: DateTime.now(),
        );

    final session = CabinetSession(
      role: UserRole.secretary,
      cabinetId: delegation.cabinetId,
      displayName: 'Secrétaire $cleanName ($docName)',
      secretary: delegation,
      loggedAt: DateTime.now(),
    );

    _currentSession = session;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeySession, session.toJson());

    return session;
  }

  Future<void> activateAuthorizedDoctor({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String cabinetId,
    required String cloudUserId,
    LicenseSyncMode syncMode = LicenseSyncMode.cloud,
    DateTime? licenseExpiresAt,
    String? wifiSyncKey,
  }) async {
    final now = DateTime.now();
    final profile = DoctorProfile(
      nom: normalize(nom),
      prenom: prenom.trim(),
      orderNumber: orderNumber.trim(),
      licenseKey: '',
      cabinetId: cabinetId,
      syncMode: syncMode,
      licenseExpiresAt: licenseExpiresAt,
      activatedAt: now,
    );
    final session = CabinetSession(
      role: UserRole.doctor,
      cabinetId: cabinetId,
      displayName: profile.fullName,
      cloudUserId: cloudUserId,
      doctor: profile,
      syncMode: syncMode,
      licenseExpiresAt: licenseExpiresAt,
      loggedAt: now,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeyDoctorProfile, profile.toJson());
    await prefs.setString(_prefKeySession, session.toJson());
    _savedDoctorProfile = profile;
    _currentSession = session;

    if (wifiSyncKey != null && wifiSyncKey.isNotEmpty) {
      await prefs.setString('$_prefKeyWifiKeyPrefix$scopedStorageId', wifiSyncKey);
    }
    await _loadScopedSecurityPrefs(prefs);
  }

  Future<void> activateAuthorizedSecretary({
    required String cloudUserId,
    required String cabinetId,
    required String displayName,
    LicenseSyncMode syncMode = LicenseSyncMode.cloud,
    String? wifiSyncKey,
    SecretaryDelegation? delegation,
  }) async {
    final session = CabinetSession(
      role: UserRole.secretary,
      cabinetId: cabinetId,
      displayName: displayName,
      cloudUserId: cloudUserId,
      secretary: delegation,
      syncMode: syncMode,
      loggedAt: DateTime.now(),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeySession, session.toJson());
    _currentSession = session;

    if (wifiSyncKey != null && wifiSyncKey.isNotEmpty) {
      await prefs.setString('$_prefKeyWifiKeyPrefix$scopedStorageId', wifiSyncKey);
    }
    await _loadScopedSecurityPrefs(prefs);
  }

  /// Active ou désactive la synchro Cloud automatique lorsque la licence est en mode Mixte
  Future<void> setMixedCloudAutoEnabled(bool enabled) async {
    _mixedCloudAutoSync = enabled;
    final scope = scopedStorageId;
    if (scope == 'NONE') return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_prefKeyMixedCloudAutoPrefix$scope', enabled);
  }

  /// Enregistre une clé Wi-Fi reçue (par ex. via synchronisation Cloud en mode Mixte pour la secrétaire)
  Future<void> saveScopedWifiSyncKey(String key) async {
    if (key.trim().isEmpty) return;
    final scope = scopedStorageId;
    if (scope == 'NONE') return;
    _activeWifiSyncKey = key.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefKeyWifiKeyPrefix$scope', _activeWifiSyncKey!);
    if (_currentSession != null && _currentSession!.isSecretary && _currentSession!.syncMode == LicenseSyncMode.cloud) {
      _currentSession = _currentSession!.copyWith(syncMode: LicenseSyncMode.mixed);
      await prefs.setString(_prefKeySession, _currentSession!.toJson());
    }
  }

  /// Génère une clé d'appairage secrétaire locale Wi-Fi (format `DPW2.<payload>.<hmac>`)
  /// Strictement liée au cabinetId et à la clé Wi-Fi de ce médecin.
  Future<String> createWifiSecretaryKey(String secretaryName) async {
    if (!isDoctor || !allowsWifiSync) {
      throw StateError('Fonction réservée au médecin disposant d’une licence Wi-Fi ou Mixte.');
    }
    if (isTrial && activeWifiSecretaryCount >= 1) {
      throw StateError(
        'En version gratuite (3 mois), vous avez droit à 1 seule secrétaire active. '
        'Révoquez la secrétaire actuelle pour la remplacer ou renouvelez votre abonnement.',
      );
    }
    final cleanName = normalize(secretaryName);
    if (cleanName.isEmpty || cleanName.length > 120) {
      throw StateError('Renseignez le nom de la secrétaire (120 caractères max).');
    }
    final wifiKey = _activeWifiSyncKey;
    if (wifiKey == null || wifiKey.isEmpty) {
      throw StateError('Clé réseau du cabinet manquante. Reconnectez le médecin avec sa licence DPM2.');
    }

    final now = DateTime.now();
    final sid = 'WSEC_${now.millisecondsSinceEpoch}_${sha256.convert(utf8.encode('$cleanName|${now.microsecondsSinceEpoch}')).toString().substring(0, 8)}';
    final payload = {
      'v': 1,
      'cab': activeCabinetId,
      'sid': sid,
      'sname': cleanName,
      'dname': userDisplayName,
      'wk': wifiKey,
      'iat': now.millisecondsSinceEpoch ~/ 1000,
    };
    final body = 'DPW2.${_base64UrlNoPad(utf8.encode(json.encode(payload)))}';
    final hmac = Hmac(sha256, utf8.encode(wifiKey)).convert(utf8.encode(body));
    final token = '$body.${_base64UrlNoPad(hmac.bytes.sublist(0, 16))}';

    final delegation = SecretaryDelegation(
      id: sid,
      cabinetId: activeCabinetId,
      secretaryName: cleanName,
      accessCode: token,
      isActive: true,
      createdAt: now,
    );
    _delegations.removeWhere((d) => d.id == sid);
    _delegations.add(delegation);
    await _saveDelegations();
    return token;
  }

  /// Active une session Secrétaire uniquement pour la synchronisation Wi-Fi locale (clé DPW2)
  Future<CabinetSession> activateWifiSecretaryKey(String rawToken) async {
    final cleaned = rawToken.replaceAll(RegExp(r'\s+'), '');
    final parts = cleaned.split('.');
    if (parts.length != 3 || parts[0].toUpperCase() != 'DPW2' || parts[1].isEmpty || parts[2].isEmpty) {
      throw StateError('Clé Wi-Fi secrétaire invalide. Format attendu : DPW2…');
    }
    final token = 'DPW2.${parts[1]}.${parts[2]}';

    final Map<String, dynamic> payload;
    final Uint8List actualMac;
    try {
      payload = json.decode(utf8.decode(_decodeBase64Url(parts[1]))) as Map<String, dynamic>;
      actualMac = _decodeBase64Url(parts[2]);
    } catch (_) {
      throw StateError('Clé Wi-Fi secrétaire illisible ou incomplète.');
    }

    final cab = payload['cab']?.toString() ?? '';
    final sid = payload['sid']?.toString() ?? '';
    final sname = payload['sname']?.toString() ?? '';
    final dname = payload['dname']?.toString() ?? 'Médecin';
    final wk = payload['wk']?.toString() ?? '';

    if (cab.isEmpty || !cab.startsWith('CAB-') || sid.isEmpty || sname.isEmpty || wk.isEmpty) {
      throw StateError('Clé Wi-Fi secrétaire incomplète.');
    }

    final expectedMac = Hmac(sha256, utf8.encode(wk))
        .convert(utf8.encode('DPW2.${parts[1]}'))
        .bytes
        .sublist(0, 16);
    if (actualMac.length != expectedMac.length) {
      throw StateError('Clé Wi-Fi secrétaire altérée.');
    }
    var diff = 0;
    for (var i = 0; i < expectedMac.length; i++) {
      diff |= expectedMac[i] ^ actualMac[i];
    }
    if (diff != 0) {
      throw StateError('Signature de la clé Wi-Fi secrétaire invalide.');
    }

    // Vérifier si cette secrétaire avait déjà été révoquée sur cet appareil
    final prefs = await SharedPreferences.getInstance();
    final safeScope = cab.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final revokedJson = prefs.getString('$_prefKeyRevokedWifiSecPrefix$safeScope');
    if (revokedJson != null && revokedJson.isNotEmpty) {
      try {
        final list = (json.decode(revokedJson) as List<dynamic>).map((e) => e.toString()).toSet();
        if (list.contains(sid)) {
          throw StateError('Cet accès secrétaire Wi-Fi a été révoqué par le médecin.');
        }
      } catch (e) {
        if (e is StateError) rethrow;
      }
    }

    final delegation = SecretaryDelegation(
      id: sid,
      cabinetId: cab,
      secretaryName: sname,
      accessCode: token,
      isActive: true,
      createdAt: DateTime.now(),
    );

    await activateAuthorizedSecretary(
      cloudUserId: sid,
      cabinetId: cab,
      displayName: 'Secrétaire $sname ($dname)',
      syncMode: LicenseSyncMode.wifi,
      wifiSyncKey: wk,
      delegation: delegation,
    );
    return _currentSession!;
  }

  /// Révoque une secrétaire Wi-Fi locale et enregistre la révocation pour propagation LAN
  Future<void> revokeWifiSecretary(String secretaryId) async {
    if (!isDoctor) return;
    await revokeDelegation(secretaryId);
    _revokedWifiSecretaryIds.add(secretaryId);
    final scope = scopedStorageId;
    if (scope != 'NONE') {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_prefKeyRevokedWifiSecPrefix$scope',
        json.encode(_revokedWifiSecretaryIds.toList()),
      );
    }
  }

  /// Applique la liste des secrétaires Wi-Fi révoquées reçue lors d'une synchro LAN
  Future<bool> mergeRevokedWifiSecretaries(Iterable<String> ids) async {
    var added = false;
    for (final id in ids) {
      final clean = id.trim();
      if (clean.isNotEmpty && _revokedWifiSecretaryIds.add(clean)) {
        added = true;
      }
    }
    if (added && scopedStorageId != 'NONE') {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_prefKeyRevokedWifiSecPrefix$scopedStorageId',
        json.encode(_revokedWifiSecretaryIds.toList()),
      );
    }
    final mySecId = _currentSession?.secretary?.id ?? _currentSession?.cloudUserId;
    return isSecretary && mySecId != null && _revokedWifiSecretaryIds.contains(mySecId);
  }

  /// Révoque une délégation secrétaire
  Future<void> revokeDelegation(String delegationId) async {
    final index = _delegations.indexWhere((d) => d.id == delegationId);
    if (index != -1) {
      final old = _delegations[index];
      _delegations[index] = SecretaryDelegation(
        id: old.id,
        cabinetId: old.cabinetId,
        secretaryName: old.secretaryName,
        accessCode: old.accessCode,
        isActive: false,
        createdAt: old.createdAt,
      );
      await _saveDelegations();
    }
  }

  Future<void> _saveDelegations() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _delegations.map((d) => d.toMap()).toList();
    await prefs.setString(_prefKeyDelegations, json.encode(list));
  }

  /// Met à jour l'identifiant de cabinet pour la session active (auto-réparation)
  Future<void> updateSessionCabinetId(String newCabinetId) async {
    if (_currentSession == null) return;
    _currentSession = _currentSession!.copyWith(cabinetId: newCabinetId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeySession, _currentSession!.toJson());
    debugPrint('[LicenseService] Cabinet ID session mis à jour : $newCabinetId');
  }

  /// Met à jour localement la date d'expiration de l'essai gratuit depuis Firebase
  Future<void> updateTrialExpiry(DateTime newExpiryUtc) async {
    if (_currentSession == null || !isTrial) return;
    final utcExp = newExpiryUtc.toUtc();
    _currentSession = _currentSession!.copyWith(licenseExpiresAt: utcExp);
    if (_savedDoctorProfile != null) {
      _savedDoctorProfile = DoctorProfile(
        nom: _savedDoctorProfile!.nom,
        prenom: _savedDoctorProfile!.prenom,
        orderNumber: _savedDoctorProfile!.orderNumber,
        licenseKey: _savedDoctorProfile!.licenseKey,
        cabinetId: _savedDoctorProfile!.cabinetId,
        syncMode: _savedDoctorProfile!.syncMode,
        licenseExpiresAt: utcExp,
        isTrial: _savedDoctorProfile!.isTrial,
        activatedAt: _savedDoctorProfile!.activatedAt,
      );
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeySession, _currentSession!.toJson());
    if (_savedDoctorProfile != null) {
      await prefs.setString(_prefKeyDoctorProfile, _savedDoctorProfile!.toJson());
    }
    final scope = scopedStorageId;
    if (scope != 'NONE') {
      await prefs.setString('$_prefKeyTrialExpiryPrefix$scope', utcExp.toIso8601String());
    }
  }

  /// Déconnexion de la session courante (pour changer de rôle ou de médecin)
  /// Les données en mémoire (stock, catalogue, sauvegardes) sont vidées par l'écran de déconnexion.
  Future<void> logout() async {
    _currentSession = null;
    _activeWifiSyncKey = null;
    _revokedWifiSecretaryIds.clear();
    _mixedCloudAutoSync = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefKeySession);
  }
}
