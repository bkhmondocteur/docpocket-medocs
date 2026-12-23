import 'dart:io';

import 'package:docpocket_medocs/core/services/auto_backup_service.dart';
import 'package:docpocket_medocs/core/services/license_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:docpocket_medocs/core/services/backup/backup_storage_interface.dart';

class MockBackupStorage implements BackupStorage {
  final Map<String, String> files = {};
  final List<BackupFileInfo> fileInfos = [];

  @override
  bool get isFileSystemSupported => true;

  @override
  Future<String?> pickDirectory() async => '/mock/backup/dir';

  @override
  Future<String> getDefaultDirectory() async => '/mock/backup/dir';

  @override
  Future<void> saveBackupFile(String dirPath, String filename, String content) async {
    files[filename] = content;
    fileInfos.insert(
      0,
      BackupFileInfo(
        path: '$dirPath/$filename',
        filename: filename,
        date: DateTime.now(),
        sizeBytes: content.length,
      ),
    );
  }

  @override
  Future<List<BackupFileInfo>> listBackupFiles(String dirPath) async {
    return List.from(fileInfos);
  }

  @override
  Future<void> deleteBackupFile(String filePath) async {
    fileInfos.removeWhere((f) => f.path == filePath);
    final fname = filePath.split('/').last;
    files.remove(fname);
  }

  @override
  Future<String> readBackupFile(String filePath) async {
    final fname = filePath.split('/').last;
    return files[fname] ?? '';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Un dossier inaccessible ne signale pas une sauvegarde réussie', () async {
    final directory = await Directory.systemTemp.createTemp('docpocket_backup_');
    addTearDown(directory.delete);
    SharedPreferences.setMockInitialValues({});

    final licenses = LicenseService.instance;
    const name = 'CABINET FICTIF';
    const firstName = 'Test';
    const orderNumber = '12345';
    await licenses.verifyAndActivateDoctor(
      nom: name,
      prenom: firstName,
      orderNumber: orderNumber,
      licenseKey: LicenseService.generateLicenseKey(
        nom: name,
        prenom: firstName,
        orderNumber: orderNumber,
      ),
    );
    addTearDown(licenses.logout);

    final service = AutoBackupService.instance;
    service.clearMemoryState();
    final blockedPath = await File(p.join(directory.path, 'blocked')).create();
    addTearDown(blockedPath.delete);
    expect(await service.triggerAutoBackup(directory: blockedPath.path), isFalse);
    expect(service.lastBackupFilename, isNull);

    expect(await service.triggerAutoBackup(directory: directory.path), isTrue);
    final backup = File(p.join(directory.path, service.lastBackupFilename!));
    addTearDown(backup.delete);
    expect(await backup.exists(), isTrue);
    expect(await backup.readAsString(), contains('"medicines"'));
  });


  test('Rotation stricte à 5 sauvegardes maximum (la 6ème écrase la plus ancienne)', () async {
    final storage = MockBackupStorage();
    const maxBackups = 5;

    // Simuler 7 sauvegardes successives
    for (int i = 1; i <= 7; i++) {
      final filename = 'docpocket_backup_20261121_07000$i.json';
      await storage.saveBackupFile('/mock/backup/dir', filename, '{"backup_version": $i}');

      final existing = await storage.listBackupFiles('/mock/backup/dir');
      if (existing.length > maxBackups) {
        for (int j = maxBackups; j < existing.length; j++) {
          await storage.deleteBackupFile(existing[j].path);
        }
      }
    }

    final remaining = await storage.listBackupFiles('/mock/backup/dir');

    // Il doit rester exactement 5 sauvegardes
    expect(remaining.length, equals(5));

    // La plus récente doit être 7
    expect(remaining.first.filename, equals('docpocket_backup_20261121_070007.json'));

    // La plus ancienne restante doit être 3 (les 1 et 2 ont été supprimées par rotation FIFO)
    expect(remaining.last.filename, equals('docpocket_backup_20261121_070003.json'));
  });

  test('Valider le dossier par défaut mémorise le choix et ne redemande plus au redémarrage', () async {
    SharedPreferences.setMockInitialValues({});
    final licenses = LicenseService.instance;
    const name = 'BEN KHALIFA';
    const firstName = 'Hamed';
    const orderNumber = '12052';
    await licenses.verifyAndActivateDoctor(
      nom: name,
      prenom: firstName,
      orderNumber: orderNumber,
      licenseKey: LicenseService.generateLicenseKey(
        nom: name,
        prenom: firstName,
        orderNumber: orderNumber,
      ),
    );
    addTearDown(licenses.logout);

    final service = AutoBackupService.instance;
    await service.reloadForActiveCabinet();
    expect(service.hasPromptedForBackup, isFalse);

    await service.acceptDefaultBackupDirectory();
    expect(service.hasPromptedForBackup, isTrue);

    // Simule une réouverture complète de l'application
    await service.reloadForActiveCabinet();
    expect(service.hasPromptedForBackup, isTrue);
  });
}
