import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/database_service.dart';
import 'license_service.dart';
import 'backup/backup_storage.dart';
import 'backup/backup_storage_interface.dart';

/// Service de sauvegarde automatique rotative sécurisée pour DocPocket Medocs
/// - Suggère le choix d'un dossier dès le premier lancement
/// - Déclenche automatiquement une sauvegarde après chaque entrée, sortie ou modification
/// - Conserve strictement jusqu'à 5 sauvegardes (la 6ème écrase/supprime la plus ancienne)
class AutoBackupService extends ChangeNotifier {
  static final AutoBackupService instance = AutoBackupService._internal();
  AutoBackupService._internal();

  static const String _prefKeyBackupDir = 'docpocket_backup_directory_path';
  static const String _prefKeyPrompted = 'docpocket_backup_has_prompted_v2';
  static const String _prefKeyPromptedGlobal = 'docpocket_backup_has_prompted_global_v2';
  static const int maxBackups = 5;

  final BackupStorage _storage = getPlatformBackupStorage();

  String? _backupDirectoryPath;
  bool _hasPrompted = false;
  bool _isBackingUp = false;
  DateTime? _lastBackupTime;
  String? _lastBackupFilename;

  bool get isFileSystemSupported => _storage.isFileSystemSupported;
  bool get hasPromptedForBackup => _hasPrompted;
  String? get currentBackupDirectory => _backupDirectoryPath;
  DateTime? get lastBackupTime => _lastBackupTime;
  String? get lastBackupFilename => _lastBackupFilename;
  bool get isBackingUp => _isBackingUp;

  String get _scopedBackupDirKey => '${_prefKeyBackupDir}_${LicenseService.instance.scopedStorageId}';
  String get _scopedPromptedKey => '${_prefKeyPrompted}_${LicenseService.instance.scopedStorageId}';

  /// Réinitialise l'état en mémoire lors d'une déconnexion / changement de cabinet
  void clearMemoryState() {
    _backupDirectoryPath = null;
    _hasPrompted = false;
    _lastBackupTime = null;
    _lastBackupFilename = null;
  }

  /// Recharge la configuration de sauvegarde pour le cabinet actif
  Future<void> reloadForActiveCabinet() async {
    clearMemoryState();
    await init();
  }

  /// Initialise le service et charge la configuration cloisonnée par cabinet
  Future<void> init() async {
    final scope = LicenseService.instance.scopedStorageId;
    if (scope == 'NONE') return;

    final prefs = await SharedPreferences.getInstance();
    final savedDir = prefs.getString(_scopedBackupDirKey);
    _backupDirectoryPath = savedDir;
    final persistedPrompted = (prefs.getBool(_scopedPromptedKey) ?? false) ||
        (prefs.getBool(_prefKeyPromptedGlobal) ?? false);
    _hasPrompted = persistedPrompted || (savedDir != null && savedDir.trim().isNotEmpty);

    // Si aucun dossier n'a été spécifié par l'utilisateur, définir le dossier sécurisé du cabinet
    if (_backupDirectoryPath == null || _backupDirectoryPath!.trim().isEmpty) {
      try {
        _backupDirectoryPath = await _storage.getDefaultDirectory();
      } catch (_) {}
    }

    // Si des sauvegardes existent déjà dans le dossier par défaut, ne plus afficher la fenêtre au démarrage
    if (!_hasPrompted && _backupDirectoryPath != null && _backupDirectoryPath!.trim().isNotEmpty) {
      try {
        final existing = await _storage.listBackupFiles(_backupDirectoryPath!);
        if (existing.isNotEmpty) {
          _hasPrompted = true;
          await prefs.setBool(_scopedPromptedKey, true);
          await prefs.setBool(_prefKeyPromptedGlobal, true);
        }
      } catch (_) {}
    }
  }

  /// Valide définitivement le dossier par défaut pour le cabinet actif (modifiable plus tard dans les réglages)
  Future<void> acceptDefaultBackupDirectory() async {
    final scope = LicenseService.instance.scopedStorageId;
    if (_backupDirectoryPath == null || _backupDirectoryPath!.trim().isEmpty) {
      try {
        _backupDirectoryPath = await _storage.getDefaultDirectory();
      } catch (_) {}
    }
    _hasPrompted = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKeyPromptedGlobal, true);
    if (scope != 'NONE') {
      if (_backupDirectoryPath != null && _backupDirectoryPath!.trim().isNotEmpty) {
        await prefs.setString(_scopedBackupDirKey, _backupDirectoryPath!.trim());
      }
      await prefs.setBool(_scopedPromptedKey, true);
    }
    notifyListeners();
  }

  /// Enregistre que la suggestion a été présentée
  Future<void> setHasPrompted(bool value) async {
    _hasPrompted = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_scopedPromptedKey, value);
    if (value) {
      await prefs.setBool(_prefKeyPromptedGlobal, true);
    }
    notifyListeners();
  }

  /// Permet à l'utilisateur de choisir un dossier via l'explorateur
  Future<bool> chooseBackupDirectory(BuildContext context) async {
    if (!_storage.isFileSystemSupported) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Version Web : les sauvegardes sont gérées automatiquement dans le navigateur.'),
          backgroundColor: Colors.teal,
        ),
      );
      await setHasPrompted(true);
      return true;
    }

    final selected = await _storage.pickDirectory();
    if (selected != null && selected.trim().isNotEmpty) {
      final directory = selected.trim();
      if (!await triggerAutoBackup(directory: directory)) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Impossible d’écrire dans ce dossier. Utilisez l’export JSON ou choisissez un autre dossier.')),
          );
        }
        return false;
      }

      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(_scopedBackupDirKey, directory)) return false;
      _backupDirectoryPath = directory;
      await setHasPrompted(true);
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Déclenche la sauvegarde automatique avec rotation stricte sur 5 fichiers
  Future<bool> triggerAutoBackup({String? directory}) async {
    if (_isBackingUp) return false;
    final session = LicenseService.instance.currentSession;
    if (session == null || LicenseService.instance.scopedStorageId == 'NONE') {
      return false;
    }
    _isBackingUp = true;

    try {
      final targetDir = directory ??
          _backupDirectoryPath ??
          await _storage.getDefaultDirectory();
      if (directory == null) _backupDirectoryPath = targetDir;

      // 1. Générer le snapshot JSON complet
      final content = await DatabaseService.instance.exportBackupJson();
      if (!identical(session, LicenseService.instance.currentSession)) return false;

      // 2. Nom de fichier horodaté précis
      final now = DateTime.now();
      final dateStr = DateFormat('yyyyMMdd_HHmmss_SSS').format(now);
      final filename = 'docpocket_backup_$dateStr.json';

      // 3. Enregistrer le nouveau fichier
      await _storage.saveBackupFile(targetDir, filename, content);
      if (!identical(session, LicenseService.instance.currentSession)) return true;
      _lastBackupTime = now;
      _lastBackupFilename = filename;

      // 4. Rotation stricte : lister et trier les fichiers
      final existingFiles = await _storage.listBackupFiles(targetDir);

      // Si le nombre de sauvegardes dépasse 5, supprimer les plus anciennes
      if (existingFiles.length > maxBackups) {
        for (int i = maxBackups; i < existingFiles.length; i++) {
          await _storage.deleteBackupFile(existingFiles[i].path);
        }
      }

      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('[AutoBackupService] Erreur lors de la sauvegarde automatique : $e');
      return false;
    } finally {
      _isBackingUp = false;
    }
  }

  /// Retourne la liste des sauvegardes existantes (jusqu'à 5)
  Future<List<BackupFileInfo>> getExistingBackups() async {
    if (_backupDirectoryPath == null || _backupDirectoryPath!.trim().isEmpty) {
      _backupDirectoryPath = await _storage.getDefaultDirectory();
    }
    return await _storage.listBackupFiles(_backupDirectoryPath!);
  }

  /// Restaure les données à partir d'une sauvegarde
  Future<bool> restoreBackup(BackupFileInfo fileInfo) async {
    try {
      final jsonStr = await _storage.readBackupFile(fileInfo.path);
      if (jsonStr.trim().isEmpty) return false;

      await DatabaseService.instance.importBackupJson(jsonStr);
      // Après restauration, déclencher une nouvelle sauvegarde
      await triggerAutoBackup();
      notifyListeners();
      return true;
    } on StateError {
      rethrow;
    } catch (e) {
      debugPrint('[AutoBackupService] Erreur restauration : $e');
      return false;
    }
  }
}
