import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

/// Résultat d'inscription ou de vérification d'un essai gratuit 3 mois sur Firebase
class TrialRegistrationResult {
  final DateTime expiresAt;
  final bool syncedToFirebase;
  final bool alreadyExisted;

  const TrialRegistrationResult({
    required this.expiresAt,
    required this.syncedToFirebase,
    required this.alreadyExisted,
  });
}

/// État distant d'un essai gratuit lu sur Firebase RTDB
class RemoteTrialStatus {
  final bool isRevoked;
  final bool isExpired;
  final DateTime? remoteExpiry;
  final String? reason;

  const RemoteTrialStatus({
    required this.isRevoked,
    required this.isExpired,
    this.remoteExpiry,
    this.reason,
  });

  bool get mustDisconnect => isRevoked || isExpired;
}

/// Service d'inscription des licences gratuites (3 mois) dans la Console Centrale Firebase
/// (`docpocket-rdv` -> `docpocket_licenses_registry`) et d'envoi des demandes SMS de renouvellement.
class FirebaseTrialRegistryService {
  static const String firebaseRtdbBaseUrl =
      'https://docpocket-rdv-default-rtdb.europe-west1.firebasedatabase.app';
  static const String registryNode = 'docpocket_licenses_registry';
  static const int trialDurationDays = 90;
  static const String editorSmsPhone = '+21653573117';

  static String trialKeyForCabinet(String cabinetId) => 'GRATUIT-$cabinetId';

  static String cleanFirebaseKey(String key) => key.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');

  /// Inscrit l'utilisateur dans Firebase Realtime Database avec la mention GRATUIT et la durée de 90 jours (3 mois).
  /// Si un essai existe déjà pour ce cabinet, réutilise sa date d'expiration d'origine (anti-réinitialisation).
  static Future<TrialRegistrationResult> registerOrFetchTrial({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String cabinetId,
    http.Client? httpClient,
    DateTime? now,
  }) async {
    final client = httpClient ?? http.Client();
    final shouldClose = httpClient == null;
    final currentUtc = (now ?? DateTime.now()).toUtc();
    final trialKey = trialKeyForCabinet(cabinetId);
    final cleanId = cleanFirebaseKey(trialKey);
    final url = Uri.parse('$firebaseRtdbBaseUrl/$registryNode/$cleanId.json');

    try {
      // 1. Vérifier si un essai gratuit a déjà été enregistré pour ce cabinet dans Firebase
      try {
        final existingResp = await client.get(url).timeout(const Duration(seconds: 10));
        if (existingResp.statusCode == 200) {
          final rawBody = existingResp.body.trim();
          if (rawBody.isNotEmpty && rawBody != 'null') {
            final decoded = json.decode(rawBody);
            if (decoded is Map<String, dynamic>) {
              final status = decoded['status']?.toString().toLowerCase() ?? 'active';
              if (status == 'revoked') {
                throw StateError('Cet essai gratuit a été désactivé par l’éditeur. Contactez le $editorSmsPhone.');
              }
              final expStr = decoded['expiryDate']?.toString() ?? '';
              final parsedExp = _parseExpiryDate(expStr);
              if (parsedExp != null) {
                if (!parsedExp.isAfter(currentUtc)) {
                  throw StateError(
                    'Votre période gratuite de 3 mois est terminée (expirée le ${DateFormat('dd/MM/yyyy').format(parsedExp.toLocal())}). '
                    'Envoyez une demande de nouvelle licence par SMS au $editorSmsPhone.',
                  );
                }
                return TrialRegistrationResult(
                  expiresAt: parsedExp,
                  syncedToFirebase: true,
                  alreadyExisted: true,
                );
              }
            }
          }
        }
      } on StateError {
        rethrow;
      } catch (e) {
        debugPrint('[FirebaseTrialRegistry] Vérification préalable ignorée : $e');
      }

      // 2. Créer l'enregistrement GRATUIT (3 mois = 90 jours) au format exact de la Console DocPocket Keygen
      final expiresAt = DateTime.utc(
        currentUtc.year,
        currentUtc.month,
        currentUtc.day,
        23,
        59,
        59,
      ).add(const Duration(days: trialDurationDays));
      final expiryDateStr = DateFormat('yyyy-MM-dd').format(expiresAt);
      final isoNow = currentUtc.toIso8601String();
      final doctorFullName = 'Dr. ${nom.trim().toUpperCase()} ${prenom.trim()}';

      final payload = {
        'id': 'trial_${cabinetId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}',
        'app': 'DocPocket Medoc',
        'key': trialKey,
        'doctorName': doctorFullName,
        'orderNumber': orderNumber.trim(),
        'cabinetId': cabinetId,
        'syncMode': 'wifi',
        'plan': 'GRATUIT',
        'specialite': '',
        'city': '',
        'phone': '',
        'maxDevices': 2,
        'usedDevices': 1,
        'devices': <String, dynamic>{},
        'duration': '$trialDurationDays',
        'expiryDate': expiryDateStr,
        'status': 'active',
        'createdAt': isoNow,
        'lastUpdated': isoNow,
        'notes': 'GRATUIT — Essai 3 mois (90 jours) • Profil Wi-Fi uniquement • Max 1 secrétaire',
        'revokedAt': null,
      };

      var synced = false;
      try {
        final putResp = await client
            .put(
              url,
              headers: {'Content-Type': 'application/json; charset=utf-8'},
              body: utf8.encode(json.encode(payload)),
            )
            .timeout(const Duration(seconds: 12));
        synced = putResp.statusCode >= 200 && putResp.statusCode < 300;
        if (!synced) {
          debugPrint('[FirebaseTrialRegistry] PUT HTTP ${putResp.statusCode}: ${putResp.body}');
        }
      } catch (e) {
        debugPrint('[FirebaseTrialRegistry] Erreur écriture Firebase : $e');
      }

      return TrialRegistrationResult(
        expiresAt: expiresAt,
        syncedToFirebase: synced,
        alreadyExisted: false,
      );
    } finally {
      if (shouldClose) client.close();
    }
  }

  /// Rattrape silencieusement l'inscription Firebase si l'essai a été démarré hors-ligne ou avant déblocage
  static Future<void> ensureTrialRegisteredIfNeeded({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String cabinetId,
    required DateTime? expiresAt,
  }) async {
    try {
      await registerOrFetchTrial(
        nom: nom,
        prenom: prenom,
        orderNumber: orderNumber,
        cabinetId: cabinetId,
      );
    } catch (e) {
      debugPrint('[FirebaseTrialRegistry] Rattrapage silencieux ignoré : $e');
    }
  }

  /// Vérifie en direct sur Firebase si l'essai gratuit a été révoqué, suspendu ou expiré par l'éditeur.
  /// Retourne null si l'appareil est hors-ligne (ne bloque jamais en l'absence d'Internet).
  static Future<RemoteTrialStatus?> checkRemoteTrialStatus({
    required String cabinetId,
    http.Client? httpClient,
    DateTime? now,
  }) async {
    final client = httpClient ?? http.Client();
    final shouldClose = httpClient == null;
    final cleanId = cleanFirebaseKey(trialKeyForCabinet(cabinetId));
    final url = Uri.parse('$firebaseRtdbBaseUrl/$registryNode/$cleanId.json');
    final currentUtc = (now ?? DateTime.now()).toUtc();

    try {
      final resp = await client.get(url).timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return null;
      final raw = resp.body.trim();
      if (raw.isEmpty || raw == 'null') return null;

      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;

      final status = decoded['status']?.toString().trim().toLowerCase() ?? 'active';
      final parsedExp = _parseExpiryDate(decoded['expiryDate']?.toString() ?? '');

      if (status == 'revoked' || status == 'suspended') {
        return RemoteTrialStatus(
          isRevoked: true,
          isExpired: false,
          remoteExpiry: parsedExp,
          reason: status == 'suspended'
              ? 'Votre essai gratuit a été suspendu par l’éditeur. Contactez le $editorSmsPhone.'
              : 'Votre essai gratuit a été révoqué par l’éditeur. Envoyez une demande de licence au $editorSmsPhone.',
        );
      }

      if (parsedExp != null && !parsedExp.isAfter(currentUtc)) {
        return RemoteTrialStatus(
          isRevoked: false,
          isExpired: true,
          remoteExpiry: parsedExp,
          reason:
              'Votre période gratuite est terminée (échéance : ${DateFormat('dd/MM/yyyy').format(parsedExp.toLocal())}).',
        );
      }

      return RemoteTrialStatus(
        isRevoked: false,
        isExpired: false,
        remoteExpiry: parsedExp,
      );
    } catch (_) {
      return null;
    } finally {
      if (shouldClose) client.close();
    }
  }

  static DateTime? _parseExpiryDate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) return null;
    if (trimmed.length == 10) {
      return DateTime.utc(parsed.year, parsed.month, parsed.day, 23, 59, 59);
    }
    return parsed.toUtc();
  }

  /// Construit le texte SMS pré-rempli de demande de renouvellement ou de nouvelle licence
  static String buildRenewalSmsMessage({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String cabinetId,
    bool isExpired = false,
    DateTime? expiresAt,
  }) {
    final expLabel = expiresAt != null ? DateFormat('dd/MM/yyyy').format(expiresAt.toLocal()) : '—';
    final header = isExpired
        ? 'Bonjour, ma période gratuite DocPocket Medocs est terminée. Je souhaite demander une nouvelle licence.'
        : 'Bonjour, je souhaite renouveler mon abonnement DocPocket Medocs.';
    return '$header\n'
        'Médecin : Dr. ${nom.trim().toUpperCase()} ${prenom.trim()}\n'
        'N° d\'Ordre : ${orderNumber.trim()}\n'
        'Identifiant Cabinet : $cabinetId\n'
        'Échéance actuelle : $expLabel';
  }

  /// Ouvre l'application SMS du téléphone pré-remplie vers +21653573117
  static Future<bool> launchRenewalSms({
    required String nom,
    required String prenom,
    required String orderNumber,
    required String cabinetId,
    bool isExpired = false,
    DateTime? expiresAt,
  }) async {
    final message = buildRenewalSmsMessage(
      nom: nom,
      prenom: prenom,
      orderNumber: orderNumber,
      cabinetId: cabinetId,
      isExpired: isExpired,
      expiresAt: expiresAt,
    );
    final uri = Uri(
      scheme: 'sms',
      path: editorSmsPhone,
      queryParameters: {'body': message},
    );
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('[FirebaseTrialRegistry] Impossible d\'ouvrir SMS : $e');
      return false;
    }
  }
}
