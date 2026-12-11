import 'package:docpocket_medocs/core/database/database_service.dart';
import 'package:docpocket_medocs/core/services/license_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Une nouvelle licence ne récupère pas les archives globales', () async {
    const owner = 'TITULAIRE FICTIF';
    const testDoctor = 'COMPTE FICTIF';
    const ownerNumber = '12345';
    const legacyKey = 'docpocket_medocs_medicines_v3';
    const legacyStock =
        '[{"id":"legacy","cip_gtin":"100","commercial_name":"Archive"}]';
    final ownerId = LicenseService.generateCabinetId(
      nom: owner,
      orderNumber: ownerNumber,
    );

    SharedPreferences.setMockInitialValues({
      legacyKey: legacyStock,
      '${legacyKey}_$ownerId':
          '[{"id":"owner","cip_gtin":"200","commercial_name":"Stock titulaire"}]',
    });
    final licenses = LicenseService.instance;
    final database = DatabaseService.instance;
    await licenses.init();

    Future<void> activate(String name, String number) async {
      await licenses.verifyAndActivateDoctor(
        nom: name,
        prenom: 'Test',
        orderNumber: number,
        licenseKey: LicenseService.generateLicenseKey(
          nom: name,
          prenom: 'Test',
          orderNumber: number,
        ),
      );
      await database.reloadForActiveCabinet();
    }

    await activate(testDoctor, '54321');
    expect(await database.getAllMedicines(), isEmpty);

    await licenses.logout();
    await activate(owner, ownerNumber);
    expect((await database.getAllMedicines()).single.id, 'owner');

    await licenses.logout();
    await activate(testDoctor, '54321');
    expect(await database.getAllMedicines(), isEmpty);
    expect(
      (await SharedPreferences.getInstance()).getString(legacyKey),
      legacyStock,
    );
  });
}
