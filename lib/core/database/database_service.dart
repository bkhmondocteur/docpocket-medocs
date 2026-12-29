import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../../models/cabinet_auth.dart';
import '../../models/medicine.dart';
import '../../models/medicine_batch.dart';
import '../../models/stock_movement.dart';
import '../../models/stock_alert_level.dart';
import '../services/auto_backup_service.dart';
import '../services/license_service.dart';
import '../services/local_wifi_sync_service.dart';
import '../services/medicines_catalog_service.dart';
import '../services/supabase_sync_service.dart';

/// Service de stockage local 100% rapide, autonome, universel et persistant
/// Les données de stock sont protégées contre toute suppression lors des mises à jour
/// grâce à une triple redondance (SharedPreferences, miroir disque et backups rotatifs).
class DatabaseService {
  static final DatabaseService instance = DatabaseService._internal();
  DatabaseService._internal();

  static const String _prefKeyMedicines = 'docpocket_medocs_medicines_v3';
  static const String _prefKeyMovements = 'docpocket_medocs_movements_v3';
  static const String _prefKeyDeletedMedicines = 'docpocket_medocs_deleted_medicines_v1';

  final Map<String, Medicine> _medicines = {};
  final List<StockMovement> _movements = [];
  final Map<String, DateTime> _deletedMedicines = {};
  String? _activeCabinetScope;
  bool _initialized = false;

  String get _scopeId => LicenseService.instance.scopedStorageId;
  String _scopedPrefKey(String base, String scope) => '${base}_$scope';
  String _scopedMirrorFileName(String scope) => 'docpocket_database_mirror_$scope.json';
  String _scopedBackupDirName(String scope) => 'DocPocket_Backups_$scope';

  /// Vide l'état en mémoire lors d'une déconnexion ou d'un changement de cabinet
  void clearMemoryState() {
    _medicines.clear();
    _movements.clear();
    _deletedMedicines.clear();
    _activeCabinetScope = null;
    _initialized = false;
  }

  /// Recharge la base de données isolée du cabinet actif après authentification
  Future<void> reloadForActiveCabinet() async {
    clearMemoryState();
    await init();
  }

  Future<void> init() async {
    final scope = _scopeId;
    if (_initialized && _activeCabinetScope == scope) return;

    // Aucun cabinet authentifié : garder la mémoire totalement vierge et isolée
    if (scope == 'NONE') {
      _medicines.clear();
      _movements.clear();
      _deletedMedicines.clear();
      _activeCabinetScope = 'NONE';
      _initialized = true;
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final medsKey = _scopedPrefKey(_prefKeyMedicines, scope);
    final movesKey = _scopedPrefKey(_prefKeyMovements, scope);
    final deletedKey = _scopedPrefKey(_prefKeyDeletedMedicines, scope);

    // Les anciennes clés globales restent sur le disque pour une récupération explicite.
    var savedMeds = prefs.getString(medsKey);
    var savedMoves = prefs.getString(movesKey);

    // Chercher le miroir du cabinet si le stock est vide.
    if ((savedMeds == null || savedMeds.isEmpty || savedMeds == '[]') && !kIsWeb) {
      try {
        final docDir = await getApplicationDocumentsDirectory();
        final mirrorFile = File(p.join(docDir.path, _scopedMirrorFileName(scope)));
        if (await mirrorFile.exists()) {
          final content = await mirrorFile.readAsString();
          if (content.isNotEmpty) {
            final mirrorData = json.decode(content) as Map<String, dynamic>;
            final mirrorMeds = mirrorData['medicines'];
            final mirrorMoves = mirrorData['movements'];
            if (mirrorMeds != null) savedMeds = json.encode(mirrorMeds);
            if (mirrorMoves != null) savedMoves = json.encode(mirrorMoves);
            debugPrint('[DatabaseService] Récupération automatique du stock depuis le miroir disque ($scope).');
          }
        }
      } catch (e) {
        debugPrint('[DatabaseService] Erreur lecture miroir disque : $e');
      }
    }

    // Chercher une sauvegarde automatique du cabinet si le stock est vide.
    if ((savedMeds == null || savedMeds.isEmpty || savedMeds == '[]') && !kIsWeb) {
      try {
        final docDir = await getApplicationDocumentsDirectory();
        final backupDir = Directory(p.join(docDir.path, _scopedBackupDirName(scope)));
        if (await backupDir.exists()) {
          final files = backupDir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList();
          if (files.isNotEmpty) {
            files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
            final latestFile = files.first;
            final content = await latestFile.readAsString();
            final jsonBackup = json.decode(content) as Map<String, dynamic>;
            final backupMeds = jsonBackup['medicines'];
            final backupMoves = jsonBackup['movements'];
            if (backupMeds != null) savedMeds = json.encode(backupMeds);
            if (backupMoves != null) savedMoves = json.encode(backupMoves);
            debugPrint('[DatabaseService] Récupération de secours depuis le backup ($scope) : ${latestFile.path}');
          }
        }
      } catch (e) {
        debugPrint('[DatabaseService] Erreur restauration depuis backup : $e');
      }
    }

    // 5. Désérialisation des médicaments
    _medicines.clear();
    if (savedMeds != null && savedMeds.isNotEmpty) {
      try {
        final list = json.decode(savedMeds) as List<dynamic>;
        for (final item in list) {
          final map = item as Map<String, dynamic>;
          final batchesJson = map['batches'] as List<dynamic>? ?? [];
          final batches = batchesJson.map((b) => MedicineBatch.fromMap(b as Map<String, dynamic>)).toList();
          final med = Medicine.fromMap(map, batches);
          _medicines[med.cipGtin] = med;
        }
      } catch (e) {
        debugPrint('[DatabaseService] Erreur parsing médicaments : $e');
      }
    }

    // 6. Désérialisation des mouvements
    _movements.clear();
    if (savedMoves != null && savedMoves.isNotEmpty) {
      try {
        final list = json.decode(savedMoves) as List<dynamic>;
        for (final item in list) {
          _movements.add(StockMovement.fromMap(item as Map<String, dynamic>));
        }
      } catch (e) {
        debugPrint('[DatabaseService] Erreur parsing mouvements : $e');
      }
    }

    // 7. Désérialisation des suppressions (tombstones)
    _deletedMedicines.clear();
    final savedDeleted = prefs.getString(deletedKey);
    if (savedDeleted != null && savedDeleted.isNotEmpty) {
      try {
        final decoded = json.decode(savedDeleted) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final dt = DateTime.tryParse(entry.value.toString());
          if (dt != null) {
            _deletedMedicines[entry.key] = dt;
          }
        }
      } catch (e) {
        debugPrint('[DatabaseService] Erreur parsing suppressions : $e');
      }
    }
    // Nettoyer les tombstones expirées (> 90 jours)
    final purgeLimit = DateTime.now().subtract(const Duration(days: 90));
    _deletedMedicines.removeWhere((_, date) => date.isBefore(purgeLimit));

    _activeCabinetScope = scope;
    _initialized = true;

    // Si des données ont été restaurées, synchroniser immédiatement les clés cloisonnées
    if (_medicines.isNotEmpty) {
      await _persist(triggerCloudSync: false);
    }
  }

  Future<void> _persist({bool triggerCloudSync = true}) async {
    final scope = _scopeId;
    if (scope == 'NONE') return;

    final prefs = await SharedPreferences.getInstance();

    final medsJson = _medicines.values
        .map((m) => {
              ...m.toMap(),
              'batches': m.batches.map((b) => b.toMap()).toList(),
            })
        .toList();
    await prefs.setString(_scopedPrefKey(_prefKeyMedicines, scope), json.encode(medsJson));

    final movesJson = _movements.map((mov) => mov.toMap()).toList();
    await prefs.setString(_scopedPrefKey(_prefKeyMovements, scope), json.encode(movesJson));

    final deletedJson = _deletedMedicines.map((k, v) => MapEntry(k, v.toIso8601String()));
    await prefs.setString(_scopedPrefKey(_prefKeyDeletedMedicines, scope), json.encode(deletedJson));

    // Couche de redondance : miroir persistant sur disque cloisonné par cabinet
    if (!kIsWeb) {
      try {
        final docDir = await getApplicationDocumentsDirectory();
        final mirrorFile = File(p.join(docDir.path, _scopedMirrorFileName(scope)));
        final data = {
          'version': 3,
          'cabinetId': LicenseService.instance.activeCabinetId,
          'savedAt': DateTime.now().toIso8601String(),
          'medicines': medsJson,
          'movements': movesJson,
          'deletedMedicines': deletedJson,
        };
        await mirrorFile.writeAsString(json.encode(data), flush: true);
      } catch (e) {
        debugPrint('[DatabaseService] Erreur écriture miroir disque : $e');
      }
    }

    // Synchronisation instantanée selon le mode de la licence (Wi-Fi local prioritaire / Cloud)
    if (triggerCloudSync && LicenseService.instance.isAuthenticated) {
      final licenses = LicenseService.instance;
      if (licenses.allowsWifiSync) {
        LocalWifiSyncService.instance.notifyLocalMutation();
      }
      if (licenses.allowsCloudSync &&
          SupabaseSyncService.instance.isAutoSyncEnabled &&
          (licenses.activeSyncMode == LicenseSyncMode.cloud || licenses.isMixedCloudAutoEnabled)) {
        SupabaseSyncService.instance.syncStock();
      }
    }
  }

  /// Empreinte rapide de l'état local pour la détection de delta sur le réseau Wi-Fi
  String computeLocalRevisionTag() {
    var totalBoxes = 0;
    var latestMs = 0;
    for (final m in _medicines.values) {
      totalBoxes += m.totalStock;
      final ms = m.updatedAt.millisecondsSinceEpoch;
      if (ms > latestMs) latestMs = ms;
    }
    for (final d in _deletedMedicines.values) {
      final ms = d.millisecondsSinceEpoch;
      if (ms > latestMs) latestMs = ms;
    }
    return '${_medicines.length}:$totalBoxes:${_movements.length}:${_deletedMedicines.length}:$latestMs:${LicenseService.instance.revokedWifiSecretaryIds.length}';
  }

  /// Réinitialise l'ensemble des stocks et mouvements du cabinet actif pour repartir à zéro
  Future<void> clearAllStock() async {
    final scope = _scopeId;
    _medicines.clear();
    _movements.clear();
    await _persist(triggerCloudSync: false);
    if (!kIsWeb && scope != 'NONE') {
      try {
        final docDir = await getApplicationDocumentsDirectory();
        final mirrorFile = File(p.join(docDir.path, _scopedMirrorFileName(scope)));
        if (await mirrorFile.exists()) {
          await mirrorFile.delete();
        }
      } catch (_) {}
    }
    await AutoBackupService.instance.triggerAutoBackup();
    final licenses = LicenseService.instance;
    if (licenses.isAuthenticated && licenses.allowsWifiSync) {
      LocalWifiSyncService.instance.notifyLocalMutation(
        actionDescription: 'Remise à zéro du stock par le Médecin',
      );
    }
    if (licenses.isAuthenticated &&
        licenses.allowsCloudSync &&
        SupabaseSyncService.instance.isAutoSyncEnabled) {
      SupabaseSyncService.instance.syncStock(actionDescription: 'Remise à zéro du stock par le Médecin');
    }
  }

  // --------------------------------------------------------------------------
  // LECTURE & RECHERCHE
  // --------------------------------------------------------------------------
  Future<List<Medicine>> getAllMedicines({
    String? searchQuery,
    StockAlertLevel? alertFilter,
  }) async {
    await init();

    var list = _medicines.values.toList();
    list.sort((a, b) => a.commercialName.compareTo(b.commercialName));

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      final q = searchQuery.toLowerCase().trim();
      list = list.where((m) {
        final matchName = m.commercialName.toLowerCase().contains(q);
        final matchDci = m.dci.toLowerCase().contains(q);
        final matchClass = m.therapeuticClass.toLowerCase().contains(q);
        final matchLab = m.laboratory.toLowerCase().contains(q);
        final matchGtin = m.cipGtin.toLowerCase().contains(q);
        final matchBatch = m.batches.any((b) => b.batchNumber.toLowerCase().contains(q));
        return matchName || matchDci || matchClass || matchLab || matchGtin || matchBatch;
      }).toList();
    }

    if (alertFilter != null) {
      list = list.where((m) => m.overallAlertLevel == alertFilter).toList();
    }

    return list;
  }

  Future<Medicine?> getMedicineByGtin(String gtin) async {
    await init();
    final cleanGtin = gtin.trim();
    return _medicines[cleanGtin];
  }

  static String normalizeKey(String s) {
    return s.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Recherche un médicament existant par GTIN ou par identité pharmaceutique
  /// (même nom commercial, même forme galénique, même conditionnement/dosage)
  Medicine? findExistingMedicine({
    required String commercialName,
    required String form,
    required String dosage,
    String? cipGtin,
  }) {
    if (cipGtin != null && cipGtin.trim().isNotEmpty && !cipGtin.startsWith('CODE_')) {
      final byGtin = _medicines[cipGtin.trim()];
      if (byGtin != null) return byGtin;
    }

    final normName = normalizeKey(commercialName);
    final normForm = normalizeKey(form);
    final normDosage = normalizeKey(dosage);

    if (normName.isEmpty) return null;

    for (final med in _medicines.values) {
      final mName = normalizeKey(med.commercialName);
      final mForm = normalizeKey(med.form);
      final mDosage = normalizeKey(med.dosage);

      if (mName == normName && mForm == normForm && mDosage == normDosage) {
        return med;
      }
    }
    return null;
  }

  // --------------------------------------------------------------------------
  // ÉCRITURE
  // --------------------------------------------------------------------------
  Future<void> saveMedicine(Medicine medicine) async {
    await init();
    final updated = medicine.copyWith(updatedAt: DateTime.now());
    _medicines[medicine.cipGtin] = updated;
    _deletedMedicines.remove(medicine.cipGtin);
    _deletedMedicines.remove(medicine.commercialName.toLowerCase().trim());
    await _persist();
  }

  Future<void> saveBatch(MedicineBatch batch) async {
    await init();
    for (final med in _medicines.values) {
      if (med.id == batch.medicineId) {
        final existingIdx = med.batches.indexWhere((b) => b.id == batch.id);
        if (existingIdx >= 0) {
          med.batches[existingIdx] = batch;
        } else {
          med.batches.add(batch);
        }
        _medicines[med.cipGtin] = med.copyWith(updatedAt: DateTime.now());
        _deletedMedicines.remove(med.cipGtin);
        _deletedMedicines.remove(med.commercialName.toLowerCase().trim());
        break;
      }
    }
    await _persist();
  }

  /// Met à jour les informations d'un médicament (ex: nom commercial en majuscules, forme, dosage, laboratoire, GTIN/CIP)
  Future<void> updateMedicineInfo({
    required String cipGtin,
    String? newCipGtin,
    required String commercialName,
    required String dci,
    required String form,
    required String dosage,
    required String laboratory,
  }) async {
    await init();
    final existing = _medicines[cipGtin];
    if (existing == null) return;

    final cleanNewGtin = (newCipGtin != null && newCipGtin.trim().isNotEmpty)
        ? newCipGtin.trim()
        : cipGtin;

    if (cleanNewGtin != cipGtin && _medicines.containsKey(cleanNewGtin)) {
      throw Exception(
        'Le code GTIN / CIP "$cleanNewGtin" est déjà attribué à "${_medicines[cleanNewGtin]!.commercialName}".',
      );
    }

    final now = DateTime.now();
    final updated = existing.copyWith(
      cipGtin: cleanNewGtin,
      commercialName: commercialName.trim().toUpperCase(),
      dci: dci.trim(),
      form: form.trim(),
      dosage: dosage.trim(),
      laboratory: laboratory.trim(),
      updatedAt: now.add(const Duration(milliseconds: 1)),
    );

    if (cleanNewGtin != cipGtin) {
      _medicines.remove(cipGtin);
      // Tombstone uniquement sur l'ancien GTIN afin d'éviter la réapparition d'un doublon lors de la synchro
      _deletedMedicines[cipGtin] = now;
    }

    _medicines[cleanNewGtin] = updated;
    _deletedMedicines.remove(cleanNewGtin);
    _deletedMedicines.remove(updated.commercialName.toLowerCase().trim());
    await _persist();
    await AutoBackupService.instance.triggerAutoBackup();
  }

  /// Enregistre une suppression de médicament (tombstone) et synchronise avec Supabase
  Future<void> recordMedicineDeletion(String identifier) async {
    await init();
    final now = DateTime.now();
    final cleanId = identifier.trim().toLowerCase();
    _deletedMedicines[cleanId] = now;
    _deletedMedicines[identifier.trim()] = now;
    await _persist();
  }

  /// Supprime définitivement un médicament et ses mouvements du stock du cabinet
  Future<void> deleteMedicine(String cipGtin) async {
    await init();
    final now = DateTime.now();
    final med = _medicines.remove(cipGtin);
    _deletedMedicines[cipGtin] = now;
    if (med != null) {
      _deletedMedicines[med.commercialName.toLowerCase().trim()] = now;
      _deletedMedicines[normalizeKey(med.commercialName)] = now;
      _movements.removeWhere((mov) => mov.medicineId == med.id);

      // Si ce médicament figure dans le catalogue personnalisé, le retirer également
      try {
        final customMeds = await MedicinesCatalogService.instance.getCustomMedicines();
        final inCustom = customMeds.cast<CatalogMedicine?>().firstWhere(
          (m) => m != null && m.cleanCommercialName.toLowerCase() == med.commercialName.toLowerCase(),
          orElse: () => null,
        );
        if (inCustom != null) {
          await MedicinesCatalogService.instance.deleteCustomMedicine(inCustom);
        }
      } catch (_) {}
    }
    await _persist();
    await AutoBackupService.instance.triggerAutoBackup();
  }

  /// Recherche si une fiche du catalogue officiel existe déjà en stock (en excluant optionnellement un GTIN source)
  Future<Medicine?> findExistingMedicineForCatalog(
    CatalogMedicine target, {
    String? excludeCipGtin,
  }) async {
    await init();
    final normName = normalizeKey(target.cleanCommercialName);
    final normForm = normalizeKey(target.form);
    final normDosage = normalizeKey(target.packaging);

    if (normName.isEmpty) return null;

    for (final med in _medicines.values) {
      if (excludeCipGtin != null && med.cipGtin == excludeCipGtin) continue;
      if (normalizeKey(med.commercialName) == normName &&
          normalizeKey(med.form) == normForm &&
          normalizeKey(med.dosage) == normDosage) {
        return med;
      }
    }
    return null;
  }

  /// Permute un médicament saisi manuellement vers une référence de la base de données officielle.
  /// Transfère le code-barres (GTIN/CIP), les quantités, dates de péremption, numéros de lot et l'historique,
  /// puis supprime l'ancienne fiche manuelle (stock + catalogue hors base) et synchronise avec Supabase.
  Future<Medicine> swapMedicineToCatalog({
    required String sourceCipGtin,
    required CatalogMedicine targetCatalog,
    bool transferBarcodeToExisting = false,
  }) async {
    await init();
    final source = _medicines[sourceCipGtin];
    if (source == null) {
      throw Exception('Médicament source introuvable en stock.');
    }

    final existingTarget = await findExistingMedicineForCatalog(
      targetCatalog,
      excludeCipGtin: sourceCipGtin,
    );

    final now = DateTime.now();
    final updateTime = now.add(const Duration(milliseconds: 1));
    final sourceNormName = normalizeKey(source.commercialName);
    final targetNormName = normalizeKey(targetCatalog.cleanCommercialName);
    final nameChanged = sourceNormName != targetNormName;

    late Medicine result;

    if (existingTarget == null) {
      // Cas A : Le médicament officiel n'existe pas encore dans le stock ->
      // on conserve le GTIN, les lots, les quantités et les mouvements en mettant à jour toute l'identité officielle.
      result = source.copyWith(
        commercialName: targetCatalog.cleanCommercialName,
        dci: targetCatalog.dci,
        dosage: targetCatalog.packaging,
        form: targetCatalog.form,
        therapeuticClass: targetCatalog.therapeuticClass,
        laboratory: targetCatalog.laboratory,
        updatedAt: updateTime,
      );
      _medicines[sourceCipGtin] = result;

      // Mettre à jour le nom snapshot des mouvements existants
      for (int i = 0; i < _movements.length; i++) {
        final mov = _movements[i];
        if (mov.medicineId == source.id) {
          _movements[i] = StockMovement(
            id: mov.id,
            medicineId: mov.medicineId,
            batchId: mov.batchId,
            type: mov.type,
            quantity: mov.quantity,
            movementDate: mov.movementDate,
            patientIdentifier: mov.patientIdentifier,
            medicineNameSnapshot: result.commercialName,
            batchNumberSnapshot: mov.batchNumberSnapshot,
            note: mov.note,
          );
        }
      }
    } else {
      // Cas B : Le médicament officiel existe déjà en stock ->
      // on fusionne tous les lots (lot + péremption + quantité) et les mouvements vers la fiche officielle,
      // puis on supprime la fiche saisie manuellement.
      final mergedBatches = List<MedicineBatch>.from(existingTarget.batches);

      for (final sb in source.batches) {
        final sbLot = sb.batchNumber.toLowerCase().trim();
        final matchIdx = mergedBatches.indexWhere((tb) =>
            tb.batchNumber.toLowerCase().trim() == sbLot &&
            tb.expiryDate.year == sb.expiryDate.year &&
            tb.expiryDate.month == sb.expiryDate.month &&
            tb.expiryDate.day == sb.expiryDate.day);

        if (matchIdx >= 0) {
          final tb = mergedBatches[matchIdx];
          mergedBatches[matchIdx] = tb.copyWith(
            quantity: tb.quantity + sb.quantity,
            initialQuantity: tb.initialQuantity + sb.initialQuantity,
          );
        } else {
          final hasIdCollision = mergedBatches.any((tb) => tb.id == sb.id);
          mergedBatches.add(
            sb.copyWith(
              id: hasIdCollision ? 'batch_${now.millisecondsSinceEpoch}_${mergedBatches.length}' : sb.id,
              medicineId: existingTarget.id,
            ),
          );
        }
      }

      // Réaffecter tous les mouvements de la fiche source vers la fiche officielle cible
      for (int i = 0; i < _movements.length; i++) {
        final mov = _movements[i];
        if (mov.medicineId == source.id) {
          _movements[i] = StockMovement(
            id: mov.id,
            medicineId: existingTarget.id,
            batchId: mov.batchId,
            type: mov.type,
            quantity: mov.quantity,
            movementDate: mov.movementDate,
            patientIdentifier: mov.patientIdentifier,
            medicineNameSnapshot: targetCatalog.cleanCommercialName,
            batchNumberSnapshot: mov.batchNumberSnapshot,
            note: mov.note,
          );
        }
      }
      _movements.sort((a, b) => b.movementDate.compareTo(a.movementDate));

      final finalGtin = transferBarcodeToExisting ? source.cipGtin : existingTarget.cipGtin;

      _medicines.remove(source.cipGtin);
      if (finalGtin != existingTarget.cipGtin) {
        _medicines.remove(existingTarget.cipGtin);
        _deletedMedicines[existingTarget.cipGtin] = now;
      } else {
        _deletedMedicines[source.cipGtin] = now;
      }

      result = existingTarget.copyWith(
        cipGtin: finalGtin,
        commercialName: targetCatalog.cleanCommercialName,
        dci: targetCatalog.dci.isNotEmpty ? targetCatalog.dci : existingTarget.dci,
        dosage: targetCatalog.packaging.isNotEmpty ? targetCatalog.packaging : existingTarget.dosage,
        form: targetCatalog.form.isNotEmpty ? targetCatalog.form : existingTarget.form,
        therapeuticClass: targetCatalog.therapeuticClass.isNotEmpty
            ? targetCatalog.therapeuticClass
            : existingTarget.therapeuticClass,
        laboratory: targetCatalog.laboratory.isNotEmpty ? targetCatalog.laboratory : existingTarget.laboratory,
        batches: mergedBatches,
        updatedAt: updateTime,
      );
      _medicines[finalGtin] = result;
    }

    // Supprimer l'ancienne entrée du catalogue personnalisé ("Hors base") si elle existe
    try {
      final customMeds = await MedicinesCatalogService.instance.getCustomMedicines();
      final matches = customMeds
          .where((m) =>
              normalizeKey(m.cleanCommercialName) == sourceNormName &&
              (!targetCatalog.isCustom || nameChanged))
          .toList();
      for (final customMed in matches) {
        await MedicinesCatalogService.instance.deleteCustomMedicine(customMed);
      }
    } catch (_) {}

    // Propager la suppression de l'ancien nom hors-base si le nom a changé
    if (nameChanged) {
      _deletedMedicines[source.commercialName.toLowerCase().trim()] = now;
      _deletedMedicines[sourceNormName] = now;
    }

    // S'assurer que la fiche cible résultante n'est jamais bloquée par un tombstone
    _deletedMedicines.remove(result.cipGtin);
    _deletedMedicines.remove(result.commercialName.toLowerCase().trim());
    _deletedMedicines.remove(targetNormName);

    await _persist();
    await AutoBackupService.instance.triggerAutoBackup();
    return result;
  }

  // --------------------------------------------------------------------------
  // FLUX ENTRÉE EN STOCK
  // --------------------------------------------------------------------------
  Future<void> recordStockEntry({
    required Medicine medicine,
    required String batchNumber,
    required DateTime expiryDate,
    required int quantity,
    String? serialNumber,
    String? note,
  }) async {
    await init();
    final now = DateTime.now();

    // 1. Détecter si le médicament existe déjà (même nom, même forme, même conditionnement)
    Medicine targetMedicine = medicine;
    final existingMed = findExistingMedicine(
      commercialName: medicine.commercialName,
      form: medicine.form,
      dosage: medicine.dosage,
      cipGtin: medicine.cipGtin,
    );

    if (existingMed != null) {
      final oldGtin = existingMed.cipGtin;
      final newGtin = medicine.cipGtin.trim();
      final isOldAutoGenerated = oldGtin.startsWith('CODE_') || RegExp(r'^17\d{11}$').hasMatch(oldGtin);
      final isNewRealBarcode = newGtin.isNotEmpty &&
          newGtin != oldGtin &&
          !newGtin.startsWith('CODE_') &&
          !RegExp(r'^17\d{11}$').hasMatch(newGtin);

      if (isOldAutoGenerated && isNewRealBarcode && !_medicines.containsKey(newGtin)) {
        _medicines.remove(oldGtin);
        _deletedMedicines[oldGtin] = now;
        targetMedicine = existingMed.copyWith(
          cipGtin: newGtin,
          updatedAt: now.add(const Duration(milliseconds: 1)),
        );
        _medicines[newGtin] = targetMedicine;
      } else {
        targetMedicine = existingMed;
      }
    } else {
      _medicines[targetMedicine.cipGtin] = targetMedicine;
    }

    // 2. Traiter le lot : lot existant ou nouveau lot
    final cleanBatchNumber = batchNumber.trim().isEmpty ? 'SANS-LOT' : batchNumber.trim();
    MedicineBatch? targetBatch;
    for (final b in targetMedicine.batches) {
      if (b.batchNumber.toLowerCase().trim() == cleanBatchNumber.toLowerCase().trim()) {
        targetBatch = b;
        break;
      }
    }

    if (targetBatch != null) {
      // Cas A : Lot identique -> on incrémente le nombre de boîtes
      final updated = targetBatch.copyWith(
        quantity: targetBatch.quantity + quantity,
        initialQuantity: targetBatch.initialQuantity + quantity,
        expiryDate: expiryDate,
      );
      await saveBatch(updated);
    } else {
      // Cas B : Nouveau lot rattaché au médicament existant
      final newBatch = MedicineBatch(
        id: 'batch_${DateTime.now().millisecondsSinceEpoch}',
        medicineId: targetMedicine.id,
        batchNumber: cleanBatchNumber,
        expiryDate: expiryDate,
        quantity: quantity,
        initialQuantity: quantity,
        receivedDate: now,
        serialNumber: serialNumber,
      );
      await saveBatch(newBatch);
    }

    // 3. Mouvement de traçabilité
    final movement = StockMovement(
      id: 'mov_${DateTime.now().millisecondsSinceEpoch}',
      medicineId: targetMedicine.id,
      batchId: targetBatch?.id,
      type: MovementType.entry,
      quantity: quantity,
      movementDate: now,
      medicineNameSnapshot: targetMedicine.commercialName,
      batchNumberSnapshot: cleanBatchNumber,
      note: note ?? (targetBatch != null ? 'Ajout boîtes identiques' : 'Réception nouveau lot'),
    );
    await recordMovement(movement);
    await AutoBackupService.instance.triggerAutoBackup();
  }

  /// Ajoute manuellement des boîtes à un lot existant avec les mêmes caractéristiques
  Future<void> addBoxesToBatch({
    required Medicine medicine,
    required MedicineBatch batch,
    required int additionalQuantity,
    String? note,
  }) async {
    await init();
    final now = DateTime.now();

    final updated = batch.copyWith(
      quantity: batch.quantity + additionalQuantity,
      initialQuantity: batch.initialQuantity + additionalQuantity,
    );
    await saveBatch(updated);

    final movement = StockMovement(
      id: 'mov_${DateTime.now().millisecondsSinceEpoch}',
      medicineId: medicine.id,
      batchId: batch.id,
      type: MovementType.entry,
      quantity: additionalQuantity,
      movementDate: now,
      medicineNameSnapshot: medicine.commercialName,
      batchNumberSnapshot: batch.batchNumber,
      note: note ?? 'Ajout manuel (+$additionalQuantity boîte(s))',
    );
    await recordMovement(movement);
    await AutoBackupService.instance.triggerAutoBackup();
  }

  // --------------------------------------------------------------------------
  // FLUX SORTIE DU STOCK (FEFO)
  // --------------------------------------------------------------------------
  Future<Map<MedicineBatch, int>> recordStockExitFefo({
    required Medicine medicine,
    required int quantityToDeduct,
    String? patientIdentifier,
    String? note,
  }) async {
    await init();
    final now = DateTime.now();

    final deductions = medicine.deductStockFefo(quantityToDeduct);

    for (final entry in deductions.entries) {
      final batch = entry.key;
      final deductedQty = entry.value;

      await saveBatch(batch);

      final movement = StockMovement(
        id: 'mov_${DateTime.now().millisecondsSinceEpoch}_${batch.id}',
        medicineId: medicine.id,
        batchId: batch.id,
        type: MovementType.exit,
        quantity: deductedQty,
        movementDate: now,
        patientIdentifier: patientIdentifier,
        medicineNameSnapshot: medicine.commercialName,
        batchNumberSnapshot: batch.batchNumber,
        note: note ?? 'Remise patient',
      );
      await recordMovement(movement);
    }

    await AutoBackupService.instance.triggerAutoBackup();
    return deductions;
  }

  /// Sortie de stock ciblée sur un lot / une date de péremption spécifique choisi par l'utilisateur
  Future<Map<MedicineBatch, int>> recordStockExitFromBatch({
    required Medicine medicine,
    required MedicineBatch batch,
    required int quantityToDeduct,
    String? patientIdentifier,
    String? note,
  }) async {
    await init();
    if (quantityToDeduct <= 0) return {};

    final currentMed = _medicines[medicine.cipGtin] ?? medicine;
    final targetBatch = currentMed.batches.firstWhere(
      (b) => b.id == batch.id,
      orElse: () => batch,
    );

    if (targetBatch.quantity < quantityToDeduct) {
      throw Exception(
        'Stock insuffisant sur le lot ${targetBatch.batchNumber} '
        '(${targetBatch.quantity} disponible(s), $quantityToDeduct demandée(s))',
      );
    }

    final now = DateTime.now();
    targetBatch.quantity -= quantityToDeduct;

    await saveBatch(targetBatch);

    final movement = StockMovement(
      id: 'mov_${now.millisecondsSinceEpoch}_${targetBatch.id}',
      medicineId: currentMed.id,
      batchId: targetBatch.id,
      type: MovementType.exit,
      quantity: quantityToDeduct,
      movementDate: now,
      patientIdentifier: patientIdentifier,
      medicineNameSnapshot: currentMed.commercialName,
      batchNumberSnapshot: targetBatch.batchNumber,
      note: note ?? 'Remise patient',
    );
    await recordMovement(movement);
    await AutoBackupService.instance.triggerAutoBackup();

    return {targetBatch: quantityToDeduct};
  }

  // --------------------------------------------------------------------------
  // TRAÇABILITÉ
  // --------------------------------------------------------------------------
  Future<void> recordMovement(StockMovement movement) async {
    await init();
    _movements.insert(0, movement);
    await _persist();
  }

  Future<List<StockMovement>> getMovements({String? medicineId}) async {
    await init();
    if (medicineId != null) {
      return _movements.where((m) => m.medicineId == medicineId).toList();
    }
    return _movements;
  }

  // --------------------------------------------------------------------------
  // STATISTIQUES DU TABLEAU DE BORD
  // --------------------------------------------------------------------------
  Future<Map<String, int>> getDashboardStats() async {
    final all = await getAllMedicines();

    int totalBoxes = 0;
    int countExpired = 0;
    int countWarning = 0;
    int countValid = 0;

    for (final m in all) {
      totalBoxes += m.totalStock;
      for (final b in m.batches) {
        if (b.quantity > 0) {
          switch (b.alertLevel) {
            case StockAlertLevel.expired:
              countExpired += b.quantity;
              break;
            case StockAlertLevel.warning:
              countWarning += b.quantity;
              break;
            case StockAlertLevel.valid:
              countValid += b.quantity;
              break;
          }
        }
      }
    }

    return {
      'totalMedicines': all.length,
      'totalBoxes': totalBoxes,
      'countExpired': countExpired,
      'countWarning': countWarning,
      'countValid': countValid,
    };
  }

  // --------------------------------------------------------------------------
  // EXPORT / IMPORT JSON & CSV
  // --------------------------------------------------------------------------
  Future<String> exportBackupJson() async {
    final medicines = await getAllMedicines();
    final movements = await getMovements();
    final customMeds = await MedicinesCatalogService.instance.getCustomMedicines();

    final exportData = {
      'version': '2.0',
      'appName': 'DocPocket Medocs',
      'cabinetId': LicenseService.instance.activeCabinetId,
      'exportDate': DateTime.now().toIso8601String(),
      'medicines': medicines
          .map((m) => {
                ...m.toMap(),
                'batches': m.batches.map((b) => b.toMap()).toList(),
              })
          .toList(),
      'movements': movements.map((mov) => mov.toMap()).toList(),
      'deletedMedicines': _deletedMedicines.map((k, v) => MapEntry(k, v.toIso8601String())),
      'customMedicines': customMeds.map((m) => m.toMap()).toList(),
      if (LicenseService.instance.revokedWifiSecretaryIds.isNotEmpty)
        'revokedWifiSecretaries': LicenseService.instance.revokedWifiSecretaryIds.toList(),
      if (LicenseService.instance.activeSyncMode == LicenseSyncMode.mixed &&
          LicenseService.instance.isDoctor &&
          (LicenseService.instance.activeWifiSyncKey?.isNotEmpty ?? false))
        'wifiSyncKey': LicenseService.instance.activeWifiSyncKey,
    };

    return const JsonEncoder.withIndent('  ').convert(exportData);
  }

  Future<void> importBackupJson(String jsonString, {bool replace = true}) async {
    final decoded = json.decode(jsonString) as Map<String, dynamic>;
    final backupCabinetId = decoded['cabinetId']?.toString().trim() ?? '';
    final activeCab = LicenseService.instance.activeCabinetId.trim();
    if (LicenseService.instance.isAuthenticated &&
        activeCab.isNotEmpty &&
        activeCab != 'CAB_DEFAULT' &&
        backupCabinetId.isNotEmpty &&
        backupCabinetId != activeCab) {
      throw StateError(
        'Sauvegarde refusée : ce fichier appartient à un autre cabinet ($backupCabinetId) '
        'et ne peut pas être restauré dans votre cabinet ($activeCab).',
      );
    }

    final medsJson = decoded['medicines'] as List<dynamic>? ?? [];

    if (replace) {
      _medicines.clear();
      _movements.clear();
      _deletedMedicines.clear();
    }

    for (final item in medsJson) {
      final map = item as Map<String, dynamic>;
      final batchesJson = map['batches'] as List<dynamic>? ?? [];
      final batches = batchesJson.map((b) => MedicineBatch.fromMap(b as Map<String, dynamic>)).toList();
      final med = Medicine.fromMap(map, batches);
      _medicines[med.cipGtin] = med;
    }

    final movesJson = decoded['movements'] as List<dynamic>? ?? [];
    for (final item in movesJson) {
      _movements.add(StockMovement.fromMap(item as Map<String, dynamic>));
    }

    final deletedMap = decoded['deletedMedicines'] as Map<String, dynamic>? ?? {};
    for (final entry in deletedMap.entries) {
      final dt = DateTime.tryParse(entry.value.toString());
      if (dt != null) {
        _deletedMedicines[entry.key] = dt;
      }
    }

    final customMeds = decoded['customMedicines'] as List<dynamic>? ?? [];
    if (customMeds.isNotEmpty) {
      await MedicinesCatalogService.instance.mergeRemoteCustomMedicines(customMeds);
    }

    await _persist(triggerCloudSync: false);
    await AutoBackupService.instance.triggerAutoBackup();
  }

  /// Fusionne intelligemment le stock distant Cloud avec le stock local
  /// Gère les suppressions (tombstones) et les modifications avec résolution Last-Write-Wins (dernière modification)
  /// Retourne true si des modifications locales ont eu lieu
  Future<bool> mergeRemoteStockJson(String remoteJson, {String? remoteAction}) async {
    await init();
    try {
      final decoded = json.decode(remoteJson) as Map<String, dynamic>;
      final medsJson = decoded['medicines'] as List<dynamic>? ?? [];
      final movesJson = decoded['movements'] as List<dynamic>? ?? [];
      final remoteDeletedMap = decoded['deletedMedicines'] as Map<String, dynamic>? ?? {};
      final remoteCustomMeds = decoded['customMedicines'] as List<dynamic>? ?? [];
      final remoteWifiKey = decoded['wifiSyncKey']?.toString();
      if (remoteWifiKey != null &&
          remoteWifiKey.isNotEmpty &&
          (LicenseService.instance.activeWifiSyncKey == null ||
              LicenseService.instance.activeWifiSyncKey!.isEmpty)) {
        await LicenseService.instance.saveScopedWifiSyncKey(remoteWifiKey);
      }

      // Si l'action distante est une remise à zéro explicite par le Médecin
      final isClearAction = remoteAction != null && remoteAction.contains('Remise à zéro');
      if (isClearAction) {
        if (_medicines.isNotEmpty || _movements.isNotEmpty) {
          _medicines.clear();
          _movements.clear();
          _deletedMedicines.clear();
          await _persist(triggerCloudSync: false);
          return true;
        }
        return false;
      }

      bool hasChanges = false;

      // 1. Fusionner les suppressions distantes (Tombstones)
      for (final entry in remoteDeletedMap.entries) {
        final remoteDeletedAt = DateTime.tryParse(entry.value.toString());
        if (remoteDeletedAt != null) {
          final localDeletedAt = _deletedMedicines[entry.key];
          if (localDeletedAt == null || remoteDeletedAt.isAfter(localDeletedAt)) {
            _deletedMedicines[entry.key] = remoteDeletedAt;
          }
        }
      }

      // 2. Appliquer les suppressions sur le stock local
      for (final cip in _deletedMedicines.keys.toList()) {
        final deletedAt = _deletedMedicines[cip]!;
        final localMed = _medicines[cip] ?? _medicines.values.cast<Medicine?>().firstWhere(
          (m) => m != null && (m.commercialName.toLowerCase().trim() == cip.toLowerCase().trim() ||
                               normalizeKey(m.commercialName) == cip),
          orElse: () => null,
        );

        if (localMed != null) {
          if (!localMed.updatedAt.isAfter(deletedAt)) {
            _medicines.remove(localMed.cipGtin);
            _movements.removeWhere((mov) => mov.medicineId == localMed.id);
            hasChanges = true;
          } else {
            // Recréé ou modifié localement après la date de suppression
            _deletedMedicines.remove(cip);
            hasChanges = true;
          }
        }
      }

      // 3. Fusion des médicaments et lots (Règle Last-Write-Wins basée sur updatedAt)
      for (final item in medsJson) {
        final map = item as Map<String, dynamic>;
        final batchesJson = map['batches'] as List<dynamic>? ?? [];
        final remoteBatches = batchesJson.map((b) => MedicineBatch.fromMap(b as Map<String, dynamic>)).toList();
        final remoteMed = Medicine.fromMap(map, remoteBatches);

        // Vérifier si ce médicament a été supprimé
        final deletedAt = _deletedMedicines[remoteMed.cipGtin] ??
            _deletedMedicines[remoteMed.commercialName.toLowerCase().trim()] ??
            _deletedMedicines[normalizeKey(remoteMed.commercialName)];

        if (deletedAt != null) {
          if (!remoteMed.updatedAt.isAfter(deletedAt)) {
            // Supprimé plus récemment que sa date de modification distante -> ne pas réimporter !
            continue;
          } else {
            // Mis à jour à distance après la date de suppression -> ressusciter
            _deletedMedicines.remove(remoteMed.cipGtin);
            _deletedMedicines.remove(remoteMed.commercialName.toLowerCase().trim());
          }
        }

        if (!_medicines.containsKey(remoteMed.cipGtin)) {
          // Absent en local -> ajout
          _medicines[remoteMed.cipGtin] = remoteMed;
          hasChanges = true;
        } else {
          final localMed = _medicines[remoteMed.cipGtin]!;

          // Comparaison Last-Write-Wins entre version locale et version distante
          if (remoteMed.updatedAt.isAfter(localMed.updatedAt)) {
            // La version distante est PLUS RÉCENTE : remplacer complètement
            _medicines[remoteMed.cipGtin] = remoteMed;
            hasChanges = true;
          } else if (localMed.updatedAt.isAfter(remoteMed.updatedAt)) {
            // La version locale est PLUS RÉCENTE : conserver locale
          } else {
            // Même date de modification : fusion des lots
            final localBatches = List<MedicineBatch>.from(localMed.batches);
            bool medUpdated = false;

            for (final rb in remoteBatches) {
              final matchIdx = localBatches.indexWhere((b) =>
                  b.id == rb.id ||
                  b.batchNumber.toLowerCase().trim() == rb.batchNumber.toLowerCase().trim());

              if (matchIdx == -1) {
                localBatches.add(rb);
                medUpdated = true;
              } else {
                final lb = localBatches[matchIdx];
                if (rb.receivedDate.isAfter(lb.receivedDate) || rb.quantity != lb.quantity) {
                  localBatches[matchIdx] = rb;
                  medUpdated = true;
                }
              }
            }

            if (medUpdated) {
              _medicines[remoteMed.cipGtin] = localMed.copyWith(batches: localBatches);
              hasChanges = true;
            }
          }
        }
      }

      // 4. Fusion des mouvements de stock (unicité par ID de mouvement)
      final existingMoveIds = _movements.map((m) => m.id).toSet();
      for (final item in movesJson) {
        final move = StockMovement.fromMap(item as Map<String, dynamic>);
        if (!existingMoveIds.contains(move.id)) {
          final medExists = _medicines.values.any((m) => m.id == move.medicineId);
          if (medExists) {
            _movements.add(move);
            existingMoveIds.add(move.id);
            hasChanges = true;
          }
        }
      }
      _movements.sort((a, b) => b.movementDate.compareTo(a.movementDate));

      // 5. Synchroniser le catalogue de médicaments personnalisés
      if (remoteCustomMeds.isNotEmpty) {
        await MedicinesCatalogService.instance.mergeRemoteCustomMedicines(
          remoteCustomMeds,
          deletedKeys: _deletedMedicines.keys.toSet(),
        );
      }

      if (hasChanges) {
        await _persist(triggerCloudSync: false);
      }

      return hasChanges;
    } catch (e) {
      debugPrint('[DatabaseService] Erreur mergeRemoteStockJson : $e');
      return false;
    }
  }

  Future<String> exportInventoryCsv() async {
    final medicines = await getAllMedicines();
    final buffer = StringBuffer();

    buffer.writeln(
      'CIP/GTIN,Nom commercial,DCI,Dosage,Forme,Classe thérapeutique,Laboratoire,N° Lot,Date de péremption,Quantité en stock,Alerte',
    );

    for (final m in medicines) {
      if (m.batches.isEmpty) {
        buffer.writeln(
          '"${m.cipGtin}","${m.commercialName}","${m.dci}","${m.dosage}","${m.form}","${m.therapeuticClass}","${m.laboratory}","-","-",0,"Vide"',
        );
      } else {
        for (final b in m.batches) {
          buffer.writeln(
            '"${m.cipGtin}","${m.commercialName}","${m.dci}","${m.dosage}","${m.form}","${m.therapeuticClass}","${m.laboratory}","${b.batchNumber}","${b.expiryDateFormatted}",${b.quantity},"${b.alertLevel.label}"',
          );
        }
      }
    }

    return buffer.toString();
  }
}
