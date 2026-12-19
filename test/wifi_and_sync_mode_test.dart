import 'dart:convert';
import 'dart:io';

import 'package:docpocket_medocs/core/database/database_service.dart';
import 'package:docpocket_medocs/core/services/license_service.dart';
import 'package:docpocket_medocs/core/services/local_wifi_sync_service.dart';
import 'package:docpocket_medocs/core/services/medicines_catalog_service.dart';
import 'package:docpocket_medocs/core/services/wifi_sync/wifi_sync_engine.dart';
import 'package:docpocket_medocs/models/cabinet_auth.dart';
import 'package:docpocket_medocs/views/dashboard_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testPubSpki = 'MCowBQYDK2VwAyEAdd1KZfGgIeAtla6QMMdHDpaI3i5ClIos4Herf0jcTwk';
  const wifiToken =
      'DPM2.eyJub20iOiJCRU4gS0hBTElGQSIsInByZW5vbSI6IkhBTUVEIiwib3JkcmUiOiIxMjM0NSIsImNhYmluZXRfaWQiOiJDQUItVjItVEVTVFdJRkkiLCJzeW5jX21vZGUiOiJ3aWZpIiwiZXhwIjoxNzk5OTIwNDI0LCJqdGkiOiIxIn0.Nq-k9FPQN9I_THwdcHgEaSw5dUIAkpEa7k6Ry32ChjWI7nhRQRT2althpdx-7a2vkpcAqBdCQhZd_vYmyrL7Dg';
  const cloudToken =
      'DPM2.eyJub20iOiJCRU4gS0hBTElGQSIsInByZW5vbSI6IkhBTUVEIiwib3JkcmUiOiIxMjM0NSIsImNhYmluZXRfaWQiOiJDQUItVjItVEVTVENMT1VEIiwic3luY19tb2RlIjoiY2xvdWQiLCJleHAiOjE3OTk5MjA0MjQsImp0aSI6IjIifQ.47VfUFtr3xorT1XaEXmhfDz2wfLC6PSOvHLVraq04gPDjmz016csmYynnGoAYzSAbPY-XdNrpa9tgWczCSGdCA';
  const mixedToken =
      'DPM2.eyJub20iOiJCRU4gS0hBTElGQSIsInByZW5vbSI6IkhBTUVEIiwib3JkcmUiOiIxMjM0NSIsImNhYmluZXRfaWQiOiJDQUItVjItVEVTVE1JWEVEIiwic3luY19tb2RlIjoibWl4ZWQiLCJleHAiOjE3OTk5MjA0MjQsImp0aSI6IjMifQ.XNlG_52Xqojbr07Y1bE0K1oatH5S8Of3GPUbrAed4O3isVwT5ywh1OHyiQgfcbf4dN1LgO8xeffITbILM52JBQ';
  const expiredToken =
      'DPM2.eyJub20iOiJCRU4gS0hBTElGQSIsInByZW5vbSI6IkhBTUVEIiwib3JkcmUiOiIxMjM0NSIsImNhYmluZXRfaWQiOiJDQUItVjItVEVTVEVYUCIsInN5bmNfbW9kZSI6IndpZmkiLCJleHAiOjEwMDAsImp0aSI6IjQifQ.BAiQqqWbnQ20Nt0PgRIxFq2x1h5VewQr1ScFJjKIJ5GVorY_rWOxM-Cc42zMevjO0748GXBTDDoY4DQzekcFDA';

  final fixedTestNow = DateTime.utc(2026, 12, 15);

  group('Vérification Ed25519 hors-ligne et modes de licence DPM2', () {
    test('Valide wifi, cloud et mixed avec la bonne identité', () {
      final w = LicenseService.verifySignedDoctorLicense(
        nom: '  ben khalifa ',
        prenom: 'Hamed',
        orderNumber: '12345',
        license: wifiToken,
        spkiPublicKeyOverride: testPubSpki,
        now: fixedTestNow,
      );
      expect(w.syncMode, LicenseSyncMode.wifi);
      expect(w.cabinetId, 'CAB-V2-TESTWIFI');
      expect(w.wifiSyncKey.length, 64);

      final c = LicenseService.verifySignedDoctorLicense(
        nom: 'BEN KHALIFA',
        prenom: 'HAMED',
        orderNumber: '12345',
        license: cloudToken,
        spkiPublicKeyOverride: testPubSpki,
        now: fixedTestNow,
      );
      expect(c.syncMode, LicenseSyncMode.cloud);

      final m = LicenseService.verifySignedDoctorLicense(
        nom: 'BEN KHALIFA',
        prenom: 'HAMED',
        orderNumber: '12345',
        license: mixedToken,
        spkiPublicKeyOverride: testPubSpki,
        now: fixedTestNow,
      );
      expect(m.syncMode, LicenseSyncMode.mixed);
    });

    test('Refuse identité différente, signature étrangère, altération et expiration', () {
      expect(
        () => LicenseService.verifySignedDoctorLicense(
          nom: 'AUTRE MEDECIN',
          prenom: 'Hamed',
          orderNumber: '12345',
          license: wifiToken,
          spkiPublicKeyOverride: testPubSpki,
          now: fixedTestNow,
        ),
        throwsStateError,
      );

      // Mauvaise clé publique
      expect(
        () => LicenseService.verifySignedDoctorLicense(
          nom: 'BEN KHALIFA',
          prenom: 'Hamed',
          orderNumber: '12345',
          license: wifiToken,
          now: fixedTestNow,
        ),
        throwsStateError,
      );

      // Expirée
      expect(
        () => LicenseService.verifySignedDoctorLicense(
          nom: 'BEN KHALIFA',
          prenom: 'Hamed',
          orderNumber: '12345',
          license: expiredToken,
          spkiPublicKeyOverride: testPubSpki,
          now: fixedTestNow,
        ),
        throwsStateError,
      );

      // Payload altéré (changement de mode wifi -> mixed sans re-signature)
      final tamperedPayload = base64Url
          .encode(utf8.encode(json.encode({
            'nom': 'BEN KHALIFA',
            'prenom': 'HAMED',
            'ordre': '12345',
            'cabinet_id': 'CAB-V2-TESTWIFI',
            'sync_mode': 'mixed',
            'exp': 1799920424,
            'jti': '1',
          })))
          .replaceAll('=', '');
      final sig = wifiToken.split('.')[2];
      expect(
        () => LicenseService.verifySignedDoctorLicense(
          nom: 'BEN KHALIFA',
          prenom: 'Hamed',
          orderNumber: '12345',
          license: 'DPM2.$tamperedPayload.$sig',
          spkiPublicKeyOverride: testPubSpki,
          now: fixedTestNow,
        ),
        throwsStateError,
      );
    });
  });

  group('Clés secrétaire Wi-Fi DPW2 & étanchéité réseau LAN', () {
    test('Clé DPW2 validée, détecte altération et gère la révocation', () async {
      SharedPreferences.setMockInitialValues({});
      final licenses = LicenseService.instance;
      await licenses.init();

      await licenses.activateAuthorizedDoctor(
        nom: 'BEN KHALIFA',
        prenom: 'Hamed',
        orderNumber: '12345',
        cabinetId: 'CAB-V2-WIFI-A',
        cloudUserId: 'WIFI_CAB-V2-WIFI-A',
        syncMode: LicenseSyncMode.wifi,
        wifiSyncKey: 'secret-cabinet-a-key-0123456789abcdef',
      );

      final dpw2 = await licenses.createWifiSecretaryKey('Sonia Ben Ali');
      expect(dpw2.startsWith('DPW2.'), isTrue);
      final secId = licenses.wifiDelegations.single.id;

      // Altération de signature refusée
      final parts = dpw2.split('.');
      await expectLater(
        licenses.activateWifiSecretaryKey('${parts[0]}.${parts[1]}.AAAAAAAAAAAAAAAAAAAAAA'),
        throwsStateError,
      );

      // Activation sur appareil secrétaire
      await licenses.logout();
      final secSession = await licenses.activateWifiSecretaryKey(dpw2);
      expect(secSession.cabinetId, 'CAB-V2-WIFI-A');
      expect(secSession.syncMode, LicenseSyncMode.wifi);
      expect(licenses.allowsWifiSync, isTrue);
      expect(licenses.allowsCloudSync, isFalse);

      // Révocation propagée par le médecin
      final revokedDetected = await licenses.mergeRevokedWifiSecretaries([secId]);
      expect(revokedDetected, isTrue);
    });

    test('Deux serveurs Wi-Fi de cabinets différents restent strictement imperméables', () async {
      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final serverDoctorA = createWifiSyncEngine();
      final serverSecretaryA = createWifiSyncEngine();
      final serverDoctorB = createWifiSyncEngine();

      String receivedBySecA = '';
      String receivedByDocB = '';

      await serverDoctorA.start(
        identitySupplier: () => (
          deviceId: 'DEV_DOC_A',
          cabinetId: 'CAB-V2-A',
          wifiSyncKey: 'key-for-cabinet-A-only',
          displayName: 'Dr. A',
          roleLabel: 'Médecin',
        ),
        revisionSupplier: () => 'rev-a-1',
        payloadSupplier: () async => json.encode({'cabinet': 'A', 'stock': 'DOLIPRANE_A'}),
        remoteConsumer: (_, _) async => false,
        onPeerDiscovered: (_) {},
      );

      await serverSecretaryA.start(
        identitySupplier: () => (
          deviceId: 'DEV_SEC_A',
          cabinetId: 'CAB-V2-A',
          wifiSyncKey: 'key-for-cabinet-A-only',
          displayName: 'Secrétaire A',
          roleLabel: 'Secrétaire',
        ),
        revisionSupplier: () => 'rev-sec-a-0',
        payloadSupplier: () async => json.encode({'cabinet': 'A', 'stock': 'VIDE'}),
        remoteConsumer: (jsonStr, _) async {
          receivedBySecA = jsonStr;
          return true;
        },
        onPeerDiscovered: (_) {},
      );

      await serverDoctorB.start(
        identitySupplier: () => (
          deviceId: 'DEV_DOC_B',
          cabinetId: 'CAB-V2-B',
          wifiSyncKey: 'key-for-cabinet-B-only',
          displayName: 'Dr. B',
          roleLabel: 'Médecin',
        ),
        revisionSupplier: () => 'rev-b-1',
        payloadSupplier: () async => json.encode({'cabinet': 'B', 'stock': 'SECRET_B'}),
        remoteConsumer: (jsonStr, _) async {
          receivedByDocB = jsonStr;
          return true;
        },
        onPeerDiscovered: (_) {},
      );

      addTearDown(() async {
        await serverDoctorA.stop();
        await serverSecretaryA.stop();
        await serverDoctorB.stop();
        HttpOverrides.global = prevHttpOverrides;
      });

      // 1. Médecin A tente de synchroniser avec Médecin B : doit échouer (403 Forbidden)
      final leakedToB = await serverDoctorA.syncWithEndpoint(
        ipAddress: '127.0.0.1',
        port: serverDoctorB.listeningPort!,
      );
      expect(leakedToB, isFalse);
      expect(receivedByDocB, isEmpty);

      // 2. Médecin A synchronise avec sa propre Secrétaire A : doit réussir
      final syncedWithSecA = await serverDoctorA.syncWithEndpoint(
        ipAddress: '127.0.0.1',
        port: serverSecretaryA.listeningPort!,
      );
      expect(syncedWithSecA, isTrue);
      expect(receivedBySecA, contains('DOLIPRANE_A'));
    });
  });

  group('Interface Dashboard adaptée au mode de licence', () {
    Future<void> pumpDashboardForMode(WidgetTester tester, LicenseSyncMode mode) async {
      final cabId = 'CAB-UI-${mode.name}';
      SharedPreferences.setMockInitialValues({
        'docpocket_backup_has_prompted_v2_$cabId': true,
        'docpocket_auto_notify_expiries': false,
      });
      await LicenseService.instance.init();
      await LicenseService.instance.activateAuthorizedDoctor(
        nom: 'BEN KHALIFA',
        prenom: 'Hamed',
        orderNumber: '12345',
        cabinetId: cabId,
        cloudUserId: 'U_${mode.name}',
        syncMode: mode,
        wifiSyncKey: 'wifi-key-${mode.name}',
      );
      await tester.runAsync(() async {
        await DatabaseService.instance.reloadForActiveCabinet();
        await MedicinesCatalogService.instance.reloadForActiveCabinet();
        await LocalWifiSyncService.instance.startIfAllowed();
      });

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(const MaterialApp(home: DashboardView()));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }

    testWidgets('Mode wifi masque totalement le Cloud Supabase', (tester) async {
      await pumpDashboardForMode(tester, LicenseSyncMode.wifi);

      expect(find.byIcon(Icons.wifi_tethering_rounded), findsOneWidget);
      expect(find.byIcon(Icons.cloud_sync_rounded), findsNothing);

      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Synchronisation Wi-Fi Locale'), findsOneWidget);
      expect(find.text('Synchronisation Cloud'), findsNothing);

      await tester.runAsync(() => LocalWifiSyncService.instance.stop());
    });

    testWidgets('Mode cloud affiche uniquement Supabase Cloud', (tester) async {
      await pumpDashboardForMode(tester, LicenseSyncMode.cloud);

      expect(find.byIcon(Icons.cloud_sync_rounded), findsOneWidget);
      expect(find.byIcon(Icons.wifi_tethering_rounded), findsNothing);

      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Synchronisation Cloud'), findsOneWidget);
      expect(find.text('Synchronisation Wi-Fi Locale'), findsNothing);

      await tester.runAsync(() => LocalWifiSyncService.instance.stop());
    });

    testWidgets('Mode mixed propose les deux options Wi-Fi et Cloud', (tester) async {
      await pumpDashboardForMode(tester, LicenseSyncMode.mixed);

      expect(find.byIcon(Icons.wifi_tethering_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Synchronisation Wi-Fi & Cloud'), findsOneWidget);
      expect(find.text('Synchronisation Cloud'), findsOneWidget);

      await tester.runAsync(() => LocalWifiSyncService.instance.stop());
    });
  });
}
