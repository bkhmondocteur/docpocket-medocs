import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:docpocket_medocs/core/database/database_service.dart';
import 'package:docpocket_medocs/core/services/firebase_trial_registry_service.dart';
import 'package:docpocket_medocs/core/services/license_service.dart';
import 'package:docpocket_medocs/models/cabinet_auth.dart';
import 'package:docpocket_medocs/models/medicine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Essai gratuit 3 mois, Firebase, 1 secrétaire Wi-Fi & étanchéité sauvegardes', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await LicenseService.instance.logout();
      DatabaseService.instance.clearMemoryState();
    });

    tearDown(() async {
      await LicenseService.instance.logout();
      DatabaseService.instance.clearMemoryState();
    });

    test('Inscription essai gratuit 3 mois pousse GRATUIT + 90j sur Firebase et réutilise l’échéance existante', () async {
      final stored = <String, String>{};
      final mockClient = MockClient((req) async {
        final key = req.url.path;
        if (req.method == 'GET') {
          return http.Response(
            stored[key] ?? 'null',
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.method == 'PUT') {
          stored[key] = req.body;
          return http.Response(
            req.body,
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Method not allowed', 405);
      });

      final cabId = LicenseService.generateCabinetId(orderNumber: '55111', nom: 'TESTEUR');
      final now = DateTime.utc(2026, 12, 29, 10, 0);
      final res = await FirebaseTrialRegistryService.registerOrFetchTrial(
        nom: 'TESTEUR',
        prenom: 'Ali',
        orderNumber: '55111',
        cabinetId: cabId,
        httpClient: mockClient,
        now: now,
      );

      expect(res.syncedToFirebase, isTrue);
      expect(res.alreadyExisted, isFalse);
      expect(stored.length, 1);

      final savedPayload = json.decode(stored.values.first) as Map<String, dynamic>;
      expect(savedPayload['app'], 'DocPocket Medoc');
      expect(savedPayload['plan'], 'GRATUIT');
      expect(savedPayload['duration'], '90');
      expect(savedPayload['syncMode'], 'wifi');
      expect(savedPayload['cabinetId'], cabId);
      expect(savedPayload['notes'].toString(), contains('GRATUIT'));

      // Une réinscription 10 jours plus tard reprend la même date d'expiration (pas de reset)
      final res2 = await FirebaseTrialRegistryService.registerOrFetchTrial(
        nom: 'TESTEUR',
        prenom: 'Ali',
        orderNumber: '55111',
        cabinetId: cabId,
        httpClient: mockClient,
        now: now.add(const Duration(days: 10)),
      );
      expect(res2.alreadyExisted, isTrue);
      expect(res2.expiresAt, res.expiresAt);

      // Après 91 jours, l'essai expiré est refusé
      await expectLater(
        FirebaseTrialRegistryService.registerOrFetchTrial(
          nom: 'TESTEUR',
          prenom: 'Ali',
          orderNumber: '55111',
          cabinetId: cabId,
          httpClient: mockClient,
          now: now.add(const Duration(days: 91)),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('Essai gratuit impose Wi-Fi uniquement, max 1 secrétaire active et clé Wi-Fi isolée', () async {
      final licenses = LicenseService.instance;
      final cabId = LicenseService.generateCabinetId(orderNumber: '44222', nom: 'TRIALDOC');
      final expiry = DateTime.now().toUtc().add(const Duration(days: 90));

      await licenses.activateFreeTrialDoctor(
        nom: 'TRIALDOC',
        prenom: 'Sami',
        orderNumber: '44222',
        cabinetId: cabId,
        expiresAt: expiry,
      );

      expect(licenses.isTrial, isTrue);
      expect(licenses.activeSyncMode, LicenseSyncMode.wifi);
      expect(licenses.allowsWifiSync, isTrue);
      expect(licenses.allowsCloudSync, isFalse);
      expect(licenses.maxActiveSecretaries, 1);

      // 1ère secrétaire Wi-Fi autorisée
      final key1 = await licenses.createWifiSecretaryKey('AMIRA');
      expect(key1.startsWith('DPW2.'), isTrue);
      expect(licenses.activeWifiSecretaryCount, 1);

      // 2ème secrétaire refusée tant que la 1ère est active
      await expectLater(
        licenses.createWifiSecretaryKey('SALMA'),
        throwsA(isA<StateError>()),
      );

      // Après révocation de la 1ère, une nouvelle secrétaire peut être créée
      final firstId = licenses.wifiDelegations.first.id;
      await licenses.revokeWifiSecretary(firstId);
      expect(licenses.activeWifiSecretaryCount, 0);
      final key2 = await licenses.createWifiSecretaryKey('SALMA');
      expect(key2.startsWith('DPW2.'), isTrue);
      expect(licenses.activeWifiSecretaryCount, 1);
    });

    test('Une sauvegarde liée au cabinet A est strictement refusée dans un faux cabinet B', () async {
      final licenses = LicenseService.instance;
      final db = DatabaseService.instance;

      // Cabinet A (vrai médecin)
      final cabA = LicenseService.generateCabinetId(orderNumber: '12052', nom: 'VRAIMED');
      await licenses.activateFreeTrialDoctor(
        nom: 'VRAIMED',
        prenom: 'Hamed',
        orderNumber: '12052',
        cabinetId: cabA,
        expiresAt: DateTime.now().toUtc().add(const Duration(days: 90)),
      );
      await db.reloadForActiveCabinet();

      final now = DateTime.now();
      await db.recordStockEntry(
        medicine: Medicine(
          id: 'm1',
          cipGtin: '6190000000001',
          commercialName: 'DOLIPRANE 1000',
          dci: 'PARACETAMOL',
          dosage: '1000 mg',
          form: 'Comprimé',
          therapeuticClass: 'Antalgique',
          laboratory: 'SANOFI',
          createdAt: now,
          updatedAt: now,
        ),
        batchNumber: 'LOT-A',
        expiryDate: now.add(const Duration(days: 365)),
        quantity: 5,
      );

      final backupJsonA = await db.exportBackupJson();
      expect(json.decode(backupJsonA)['cabinetId'], cabA);

      // Cabinet B (faux numéro d'ordre)
      await licenses.logout();
      final cabB = LicenseService.generateCabinetId(orderNumber: '99999', nom: 'FAUXMED');
      await licenses.activateFreeTrialDoctor(
        nom: 'FAUXMED',
        prenom: 'Fake',
        orderNumber: '99999',
        cabinetId: cabB,
        expiresAt: DateTime.now().toUtc().add(const Duration(days: 90)),
      );
      await db.reloadForActiveCabinet();

      // Stock vide dans le faux cabinet
      expect(await db.getAllMedicines(), isEmpty);

      // Restauration de la sauvegarde du Cabinet A dans le Cabinet B -> REFUSÉE !
      await expectLater(
        db.importBackupJson(backupJsonA, replace: true),
        throwsA(isA<StateError>()),
      );
      expect(await db.getAllMedicines(), isEmpty);

      // Message SMS de renouvellement contient bien les infos et le numéro éditeur
      final sms = FirebaseTrialRegistryService.buildRenewalSmsMessage(
        nom: 'VRAIMED',
        prenom: 'Hamed',
        orderNumber: '12052',
        cabinetId: cabA,
        isExpired: true,
      );
      expect(sms, contains('12052'));
      expect(sms, contains(cabA));
      expect(FirebaseTrialRegistryService.editorSmsPhone, '+21653573117');
    });

    test('checkRemoteTrialStatus détecte une révocation ou suspension sur Firebase', () async {
      final cab = LicenseService.generateCabinetId(orderNumber: '458912', nom: 'BEN KHALIFA');
      final mockRevoked = MockClient((req) async => http.Response(
            json.encode({
              'status': 'revoked',
              'expiryDate': '2027-03-29',
              'plan': 'GRATUIT',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));

      final statusRevoked = await FirebaseTrialRegistryService.checkRemoteTrialStatus(
        cabinetId: cab,
        httpClient: mockRevoked,
      );
      expect(statusRevoked, isNotNull);
      expect(statusRevoked!.isRevoked, isTrue);
      expect(statusRevoked.mustDisconnect, isTrue);

      final mockActive = MockClient((req) async => http.Response(
            json.encode({
              'status': 'active',
              'expiryDate': '2027-03-29',
              'plan': 'GRATUIT',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));
      final statusActive = await FirebaseTrialRegistryService.checkRemoteTrialStatus(
        cabinetId: cab,
        httpClient: mockActive,
        now: DateTime.utc(2026, 12, 29),
      );
      expect(statusActive, isNotNull);
      expect(statusActive!.mustDisconnect, isFalse);
    });
  });
}
