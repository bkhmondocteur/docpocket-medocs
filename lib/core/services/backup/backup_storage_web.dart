import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../license_service.dart';
import 'backup_storage_interface.dart';

BackupStorage getBackupStorage() => BackupStorageWeb();

class BackupStorageWeb implements BackupStorage {
  static const String _webBackupsKey = 'docpocket_web_backups_metadata';

  String get _scope => LicenseService.instance.scopedStorageId;
  String _metaKey(String scope) => '${_webBackupsKey}_$scope';
  String _contentKey(String scope, String filename) => 'web_backup_content_${scope}_$filename';

  @override
  bool get isFileSystemSupported => false;

  @override
  Future<String?> pickDirectory() async => 'Stockage local du navigateur (Web)';

  @override
  Future<String> getDefaultDirectory() async => 'Stockage local du navigateur (Web)';

  @override
  Future<void> saveBackupFile(String dirPath, String filename, String content) async {
    final scope = _scope;
    final existing = await listBackupFiles(dirPath);
    final prefs = await SharedPreferences.getInstance();

    final rawList = <Map<String, dynamic>>[];
    rawList.add({
      'path': filename,
      'filename': filename,
      'date': DateTime.now().toIso8601String(),
      'size': utf8.encode(content).length,
    });
    final contentKey = _contentKey(scope, filename);
    final metaKey = _metaKey(scope);

    for (final b in existing) {
      rawList.add({
        'path': b.filename,
        'filename': b.filename,
        'date': b.date.toIso8601String(),
        'size': b.sizeBytes,
      });
    }

    if (!await prefs.setString(contentKey, content)) {
      throw StateError('Le navigateur a refusé le contenu de la sauvegarde.');
    }

    final saved = rawList.take(5).toList();
    try {
      if (!await prefs.setString(metaKey, json.encode(saved))) {
        throw StateError('Le navigateur a refusé l’index des sauvegardes.');
      }
    } catch (_) {
      await prefs.remove(contentKey);
      rethrow;
    }

    for (final backup in rawList.skip(5)) {
      await prefs.remove(_contentKey(scope, backup['filename'] as String));
    }
  }

  @override
  Future<List<BackupFileInfo>> listBackupFiles(String dirPath) async {
    final metaKey = _metaKey(_scope);
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = prefs.getString(metaKey);
    if (jsonStr == null || jsonStr.isEmpty) return [];

    try {
      final list = json.decode(jsonStr) as List<dynamic>;
      final result = <BackupFileInfo>[];
      for (final item in list) {
        final map = item as Map<String, dynamic>;
        result.add(BackupFileInfo(
          path: map['path'] as String,
          filename: map['filename'] as String,
          date: DateTime.parse(map['date'] as String),
          sizeBytes: map['size'] as int? ?? 0,
        ));
      }
      result.sort((a, b) => b.date.compareTo(a.date));
      return result;
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> deleteBackupFile(String filePath) async {
    final scope = _scope;
    final files = await listBackupFiles('');
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_contentKey(scope, filePath));
    files.removeWhere((f) => f.path == filePath || f.filename == filePath);
    final meta = files.map((f) => {
      'path': f.path,
      'filename': f.filename,
      'date': f.date.toIso8601String(),
      'size': f.sizeBytes,
    }).toList();
    await prefs.setString(_metaKey(scope), json.encode(meta));
  }

  @override
  Future<String> readBackupFile(String filePath) async {
    final contentKey = _contentKey(_scope, filePath);
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(contentKey) ?? '';
  }
}
