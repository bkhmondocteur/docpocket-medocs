import 'dart:convert';

import 'package:docpocket_medocs/core/database/database_service.dart';
import 'package:docpocket_medocs/core/services/license_service.dart';
import 'package:docpocket_medocs/core/services/medicines_catalog_service.dart';
import 'package:docpocket_medocs/views/dashboard_view.dart';
import 'package:docpocket_medocs/views/stock_entry_view.dart';
import 'package:docpocket_medocs/views/stock_exit_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> seedActiveCabinet() async {
    const cabId = 'CAB-V2-TEST1234';
    final medPayload = json.encode([
      {
        'id': 'med_1',
        'cip_gtin': '6191234567890',
        'commercial_name': 'ACTAFON 160MG',
        'dci': 'PARACETAMOL',
        'dosage': 'Boîte de 10',
        'form': 'Comprimé',
        'therapeutic_class': 'Antalgique',
        'laboratory': 'OPALIA',
        'created_at': DateTime(2026, 1, 1).toIso8601String(),
        'updated_at': DateTime(2026, 1, 1).toIso8601String(),
        'batches': [
          {
            'id': 'lot_1',
            'medicine_id': 'med_1',
            'batch_number': 'L001',
            'expiry_date': DateTime.now().add(const Duration(days: 45)).toIso8601String(),
            'quantity': 5,
            'initial_quantity': 5,
            'received_date': DateTime(2026, 1, 1).toIso8601String(),
          },
        ],
      },
    ]);

    SharedPreferences.setMockInitialValues({
      'docpocket_medocs_medicines_v3_$cabId': medPayload,
      'docpocket_backup_has_prompted_v2_$cabId': true,
      'docpocket_auto_notify_expiries': false,
    });

    await LicenseService.instance.init();
    await LicenseService.instance.activateAuthorizedDoctor(
      nom: 'BEN KHALIFA',
      prenom: 'Hamed',
      orderNumber: '12345',
      cabinetId: cabId,
      cloudUserId: 'user-test-1',
    );
    await DatabaseService.instance.reloadForActiveCabinet();
    await MedicinesCatalogService.instance.reloadForActiveCabinet();
  }

  testWidgets('Dashboard affiche le nouveau design sans debordement sur mobile', (tester) async {
    await tester.runAsync(seedActiveCabinet);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: DashboardView()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('DocPocket Médocs'), findsOneWidget);
    expect(find.text('Scanner rapidement'), findsOneWidget);
    expect(find.text('Entrée stock'), findsOneWidget);
    expect(find.text('Sortie stock'), findsOneWidget);
    expect(find.text('Explorer le stock'), findsOneWidget);
    expect(find.text('A-Z'), findsOneWidget);
    expect(find.text('Péremption'), findsOneWidget);
    expect(find.text('Laboratoire'), findsOneWidget);
    expect(find.text('Gestion des péremptions'), findsOneWidget);
    expect(find.text('Périmés'), findsOneWidget);
    expect(find.text('Gérer'), findsOneWidget);

    // Ouvre "Explorer le stock" et vérifie la liste des médicaments sans débordement
    await tester.tap(find.text('Explorer le stock'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('ACTAFON 160MG'), findsOneWidget);
    expect(find.text('A-Z'), findsOneWidget);
    expect(find.text('Péremption'), findsOneWidget);
    expect(find.text('Laboratoire'), findsOneWidget);
  });

  testWidgets('Le bouton de validation Entree en Stock reste fixe meme en scrollant', (tester) async {
    await tester.runAsync(seedActiveCabinet);
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: StockEntryView()));
    await tester.pumpAndSettle();

    final buttonFinder = find.text('Valider l\'Entrée en Stock');
    expect(buttonFinder, findsOneWidget);
    final rectBefore = tester.getRect(buttonFinder);

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();

    final rectAfter = tester.getRect(buttonFinder);
    expect(rectAfter.top, closeTo(rectBefore.top, 0.1));
    expect(rectAfter.bottom, lessThanOrEqualTo(700));
  });

  testWidgets('Le bouton de validation Sortie de Stock reste fixe meme en scrollant', (tester) async {
    final meds = await tester.runAsync(() async {
      await seedActiveCabinet();
      return DatabaseService.instance.getAllMedicines();
    });
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(MaterialApp(home: StockExitView(initialMedicine: meds!.first)));
    await tester.pumpAndSettle();

    final buttonFinder = find.text('Confirmer la Remise au Patient');
    expect(buttonFinder, findsOneWidget);
    final rectBefore = tester.getRect(buttonFinder);

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();

    final rectAfter = tester.getRect(buttonFinder);
    expect(rectAfter.top, closeTo(rectBefore.top, 0.1));
    expect(rectAfter.bottom, lessThanOrEqualTo(700));
  });
}
