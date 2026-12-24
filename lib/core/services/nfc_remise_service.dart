import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../models/medicine.dart';
import '../database/database_service.dart';
import 'auto_backup_service.dart';
import 'medicines_catalog_service.dart';

class RemiseTransferItem {
  String commercialName;
  String dci;
  String form;
  String dosageOrConditionnement;
  String batchNumber;
  DateTime expiryDate;
  String barcode;
  int quantity;
  bool expiryMissingInPayload;

  RemiseTransferItem({
    required this.commercialName,
    required this.dci,
    required this.form,
    required this.dosageOrConditionnement,
    required this.batchNumber,
    required this.expiryDate,
    required this.barcode,
    required this.quantity,
    this.expiryMissingInPayload = false,
  });
}

class RemiseTransferPayload {
  final String id;
  final DateTime dateTime;
  final String laboratory;
  final String delegateName;
  final List<RemiseTransferItem> items;

  RemiseTransferPayload({
    required this.id,
    required this.dateTime,
    required this.laboratory,
    required this.delegateName,
    required this.items,
  });
}

/// Service partagé LaboPocket Pro <-> DocPocket Medocs (protocole LBP1:)
/// Gère à la fois le lecteur NFC natif (ReaderMode IsoDep) et l'analyse du QR Code de remise.
class NfcRemiseService {
  NfcRemiseService._();
  static final NfcRemiseService instance = NfcRemiseService._();

  static const String protocolPrefix = 'LBP1:';
  static const MethodChannel _methodChannel = MethodChannel('com.docpocket.medocs/nfc');
  static const EventChannel _eventChannel = EventChannel('com.docpocket.medocs/nfc_events');

  bool get isAndroidNative => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool isLaboPocketRemise(String? raw) {
    if (raw == null) return false;
    return raw.trim().startsWith(protocolPrefix);
  }

  static DateTime? tryParseIsoOrFrDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final s = raw.trim();
    final iso = DateTime.tryParse(s);
    if (iso != null) return DateTime(iso.year, iso.month, iso.day, 23, 59, 59);

    final mFr = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(s);
    if (mFr != null) {
      final d = int.parse(mFr.group(1)!);
      final m = int.parse(mFr.group(2)!);
      final y = int.parse(mFr.group(3)!);
      return DateTime(y, m, d, 23, 59, 59);
    }

    final mMy = RegExp(r'^(\d{1,2})[/-](\d{4})$').firstMatch(s);
    if (mMy != null) {
      final m = int.parse(mMy.group(1)!);
      final y = int.parse(mMy.group(2)!);
      final lastDay = DateTime(y, m + 1, 0).day;
      return DateTime(y, m, lastDay, 23, 59, 59);
    }
    return null;
  }

  static RemiseTransferPayload parsePayload(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith(protocolPrefix)) {
      throw const FormatException('Code non reconnu comme une remise LaboPocket Pro.');
    }

    final jsonPart = trimmed.substring(protocolPrefix.length);
    final map = json.decode(jsonPart) as Map<String, dynamic>;
    final rawItems = map['items'] as List<dynamic>? ?? [];
    if (rawItems.isEmpty) {
      throw const FormatException('La remise ne contient aucun médicament.');
    }

    final defaultExpiry = DateTime(DateTime.now().year + 2, DateTime.now().month, 28, 23, 59, 59);
    final parsedItems = <RemiseTransferItem>[];

    for (final rawItem in rawItems) {
      final m = rawItem as Map<String, dynamic>;
      final name = (m['n'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final expStr = (m['e'] ?? '').toString().trim();
      final parsedExp = tryParseIsoOrFrDate(expStr);
      parsedItems.add(
        RemiseTransferItem(
          commercialName: name,
          dci: (m['d'] ?? '').toString().trim(),
          form: (m['f'] ?? 'Comprimé').toString().trim(),
          dosageOrConditionnement: (m['c'] ?? '').toString().trim(),
          batchNumber: (m['l'] ?? '').toString().trim(),
          expiryDate: parsedExp ?? defaultExpiry,
          barcode: (m['b'] ?? '').toString().trim(),
          quantity: (m['q'] as num?)?.toInt().clamp(1, 100000) ?? 1,
          expiryMissingInPayload: parsedExp == null,
        ),
      );
    }

    if (parsedItems.isEmpty) {
      throw const FormatException('Aucun médicament valide dans cette remise.');
    }

    return RemiseTransferPayload(
      id: (map['id'] ?? '').toString(),
      dateTime: DateTime.tryParse((map['dt'] ?? '').toString()) ?? DateTime.now(),
      laboratory: (map['lab'] ?? '').toString().trim(),
      delegateName: (map['del'] ?? '').toString().trim(),
      items: parsedItems,
    );
  }

  Future<bool> isNfcSupported() async {
    if (!isAndroidNative) return false;
    try {
      return await _methodChannel.invokeMethod<bool>('isNfcSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isNfcEnabled() async {
    if (!isAndroidNative) return false;
    try {
      return await _methodChannel.invokeMethod<bool>('isNfcEnabled') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openNfcSettings() async {
    if (!isAndroidNative) return;
    try {
      await _methodChannel.invokeMethod('openNfcSettings');
    } catch (_) {}
  }

  Future<void> startReaderMode() async {
    if (!isAndroidNative) {
      throw PlatformException(code: 'UNSUPPORTED', message: 'NFC disponible uniquement sur Android.');
    }
    await _methodChannel.invokeMethod('startReaderMode');
  }

  Future<void> stopReaderMode() async {
    if (!isAndroidNative) return;
    try {
      await _methodChannel.invokeMethod('stopReaderMode');
    } catch (_) {}
  }

  Stream<Map<String, dynamic>> get nfcEvents {
    if (!isAndroidNative) return const Stream.empty();
    return _eventChannel.receiveBroadcastStream().map((ev) {
      return Map<String, dynamic>.from(ev as Map);
    });
  }

  /// Importe tous les échantillons d'une remise LaboPocket Pro dans le stock DocPocket Medoc
  Future<int> importPayloadToStock(
    RemiseTransferPayload payload, {
    required String sourceLabel,
  }) async {
    final now = DateTime.now();
    int totalBoxes = 0;

    for (var i = 0; i < payload.items.length; i++) {
      final item = payload.items[i];
      if (item.quantity <= 0) continue;

      final existing = DatabaseService.instance.findExistingMedicine(
        commercialName: item.commercialName,
        form: item.form,
        dosage: item.dosageOrConditionnement,
        cipGtin: item.barcode,
      );

      final resolvedBarcode = item.barcode.isNotEmpty
          ? item.barcode
          : (existing?.cipGtin ?? 'CODE_${item.commercialName.hashCode.abs()}_${now.millisecondsSinceEpoch % 10000}_$i');

      final targetMedicine = existing ??
          Medicine(
            id: 'med_${now.millisecondsSinceEpoch}_$i',
            cipGtin: resolvedBarcode,
            commercialName: item.commercialName.toUpperCase(),
            dci: item.dci,
            dosage: item.dosageOrConditionnement,
            form: item.form.isNotEmpty ? item.form : 'Comprimé',
            therapeuticClass: 'Échantillon Médical',
            laboratory: payload.laboratory.isNotEmpty ? payload.laboratory : 'Laboratoire',
            createdAt: now,
            updatedAt: now,
          );

      final noteParts = <String>[
        'Réception $sourceLabel (LaboPocket Pro)',
        if (payload.delegateName.isNotEmpty) 'Délégué : ${payload.delegateName}',
        if (payload.laboratory.isNotEmpty) payload.laboratory,
      ];

      await DatabaseService.instance.recordStockEntry(
        medicine: targetMedicine,
        batchNumber: item.batchNumber.isNotEmpty ? item.batchNumber : 'SANS-LOT',
        expiryDate: item.expiryDate,
        quantity: item.quantity,
        note: noteParts.join(' • '),
      );
      totalBoxes += item.quantity;

      // Mémoriser également hors base si le médicament n'existe pas dans le dictionnaire officiel
      if (!MedicinesCatalogService.instance.isOfficialMedicineSync(
        commercialName: targetMedicine.commercialName,
        form: targetMedicine.form,
        dosage: targetMedicine.dosage,
      )) {
        try {
          await MedicinesCatalogService.instance.addCustomMedicine(
            commercialName: targetMedicine.commercialName,
            dci: targetMedicine.dci,
            form: targetMedicine.form,
            packagingOrVolume: targetMedicine.dosage,
            laboratory: targetMedicine.laboratory,
          );
        } catch (_) {}
      }
    }

    await AutoBackupService.instance.triggerAutoBackup();
    return totalBoxes;
  }
}
