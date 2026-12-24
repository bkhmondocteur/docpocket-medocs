import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/constants/app_colors.dart';
import '../../core/formatters/strict_date_formatter.dart';
import '../../core/services/nfc_remise_service.dart';
import 'camera_scanner_modal.dart';

/// Hub de réception depuis LaboPocket Pro : écoute NFC en direct + bouton Scan QR Code
class RemiseReceiveHubDialog extends StatefulWidget {
  const RemiseReceiveHubDialog({super.key});

  static Future<bool?> show(BuildContext context) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const RemiseReceiveHubDialog(),
    );
  }

  @override
  State<RemiseReceiveHubDialog> createState() => _RemiseReceiveHubDialogState();
}

class _RemiseReceiveHubDialogState extends State<RemiseReceiveHubDialog> {
  StreamSubscription<Map<String, dynamic>>? _nfcSub;
  String _nfcStatus = 'Initialisation…';
  bool _nfcSupported = false;
  bool _nfcEnabled = false;
  bool _handledPayload = false;

  @override
  void initState() {
    super.initState();
    _initNfc();
  }

  @override
  void dispose() {
    _nfcSub?.cancel();
    NfcRemiseService.instance.stopReaderMode();
    super.dispose();
  }

  Future<void> _initNfc() async {
    final supported = await NfcRemiseService.instance.isNfcSupported();
    if (!supported) {
      if (mounted) {
        setState(() {
          _nfcSupported = false;
          _nfcEnabled = false;
          _nfcStatus = NfcRemiseService.instance.isAndroidNative
              ? 'Cet appareil ne dispose pas de puce NFC. Utilisez le QR Code ci-dessous.'
              : 'Transfert NFC disponible sur APK Android. Utilisez le QR Code ou la douchette.';
        });
      }
      return;
    }

    final enabled = await NfcRemiseService.instance.isNfcEnabled();
    if (!enabled) {
      if (mounted) {
        setState(() {
          _nfcSupported = true;
          _nfcEnabled = false;
          _nfcStatus = 'Le NFC est désactivé sur votre téléphone.';
        });
      }
      return;
    }

    _nfcSub = NfcRemiseService.instance.nfcEvents.listen((event) {
      if (!mounted || _handledPayload) return;
      if (event['type'] == 'payload' && event['data'] is String) {
        _handledPayload = true;
        _openConfirmPayload(event['data'] as String, sourceLabel: 'NFC');
      } else if (event['type'] == 'error' && event['message'] != null) {
        setState(() => _nfcStatus = event['message'].toString());
      }
    });

    try {
      await NfcRemiseService.instance.startReaderMode();
      if (mounted) {
        setState(() {
          _nfcSupported = true;
          _nfcEnabled = true;
          _nfcStatus = 'NFC prêt : approchez le téléphone du délégué (LaboPocket Pro)…';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _nfcSupported = true;
          _nfcEnabled = false;
          _nfcStatus = 'Impossible de démarrer le NFC : $e';
        });
      }
    }
  }

  Future<void> _openConfirmPayload(String raw, {required String sourceLabel}) async {
    await NfcRemiseService.instance.stopReaderMode();
    if (!mounted) return;
    final imported = await RemiseReceptionDialog.show(context, raw, sourceLabel: sourceLabel);
    if (!mounted) return;
    if (imported == true) {
      Navigator.of(context).pop(true);
    } else {
      _handledPayload = false;
      if (_nfcSupported && _nfcEnabled) {
        NfcRemiseService.instance.startReaderMode();
      }
    }
  }

  Future<void> _scanRemiseQr() async {
    final code = await CameraScannerModal.show(context);
    if (code == null || !mounted) return;
    if (!NfcRemiseService.isLaboPocketRemise(code)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ce code ne correspond pas à une remise LaboPocket Pro (LBP1:).'),
          backgroundColor: AppColors.alertWarning,
        ),
      );
      return;
    }
    await _openConfirmPayload(code, sourceLabel: 'QR Code');
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Row(
        children: [
          Icon(Icons.nfc_rounded, color: AppColors.primaryBlue),
          SizedBox(width: 8),
          Expanded(child: Text('Recevoir du Délégué')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _nfcEnabled ? AppColors.alertValidLight : AppColors.primaryLight,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _nfcEnabled
                    ? AppColors.alertValid.withValues(alpha: 0.35)
                    : AppColors.primaryBlue.withValues(alpha: 0.25),
              ),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.contactless_rounded,
                  size: 40,
                  color: _nfcEnabled ? AppColors.alertValid : AppColors.primaryBlue,
                ),
                const SizedBox(height: 8),
                Text(
                  _nfcStatus,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: _nfcEnabled ? AppColors.alertValid : AppColors.slateDark,
                  ),
                ),
                if (_nfcSupported && !_nfcEnabled) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await NfcRemiseService.instance.openNfcSettings();
                    },
                    icon: const Icon(Icons.settings_rounded, size: 17),
                    label: const Text('Activer NFC dans les réglages'),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryDark,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _scanRemiseQr,
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: const Text('Scanner le QR Code de remise'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Fermer'),
        ),
      ],
    );
  }
}

/// Boîte de validation des échantillons reçus depuis LaboPocket Pro (NFC ou QR Code)
class RemiseReceptionDialog extends StatefulWidget {
  final String rawPayload;
  final String sourceLabel;

  const RemiseReceptionDialog({
    super.key,
    required this.rawPayload,
    this.sourceLabel = 'QR / NFC',
  });

  static Future<bool?> show(
    BuildContext context,
    String rawPayload, {
    String sourceLabel = 'QR / NFC',
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RemiseReceptionDialog(rawPayload: rawPayload, sourceLabel: sourceLabel),
    );
  }

  @override
  State<RemiseReceptionDialog> createState() => _RemiseReceptionDialogState();
}

class _RemiseReceptionDialogState extends State<RemiseReceptionDialog> {
  RemiseTransferPayload? _payload;
  String? _parseError;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    try {
      _payload = NfcRemiseService.parsePayload(widget.rawPayload);
    } catch (e) {
      _parseError = e.toString();
    }
  }

  Future<void> _editExpiry(RemiseTransferItem item) async {
    final ctrl = TextEditingController(text: StrictDateValidator.format(item.expiryDate));
    final updated = await showDialog<DateTime>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Péremption — ${item.commercialName}'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Date (MM/AAAA ou JJ/MM/AAAA)',
            hintText: 'Ex : 12/2027',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Annuler')),
          ElevatedButton(
            onPressed: () {
              final res = StrictDateValidator.validate(ctrl.text);
              if (res.isValid && res.parsedDate != null) {
                Navigator.of(ctx).pop(res.parsedDate);
              }
            },
            child: const Text('Valider'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated != null && mounted) {
      setState(() {
        item.expiryDate = updated;
        item.expiryMissingInPayload = false;
      });
    }
  }

  Future<void> _confirmImport() async {
    if (_payload == null || _saving) return;
    setState(() => _saving = true);
    try {
      final totalBoxes = await NfcRemiseService.instance.importPayloadToStock(
        _payload!,
        sourceLabel: widget.sourceLabel,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${_payload!.items.length} médicament(s) ($totalBoxes boîte(s)) ajouté(s) au stock via ${widget.sourceLabel} !'),
          backgroundColor: AppColors.alertValid,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur réception : $e'), backgroundColor: AppColors.alertExpired),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_parseError != null || _payload == null) {
      return AlertDialog(
        title: const Text('Erreur de lecture remise'),
        content: Text(_parseError ?? 'Contenu invalide.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Fermer')),
        ],
      );
    }

    final p = _payload!;
    final totalBoxes = p.items.fold<int>(0, (s, x) => s + x.quantity);
    final dtStr = DateFormat('dd/MM/yyyy HH:mm').format(p.dateTime.toLocal());

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        children: [
          const Icon(Icons.inventory_2_rounded, color: AppColors.primaryBlue),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Réception ${widget.sourceLabel}',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.primaryLight,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (p.laboratory.isNotEmpty)
                    Text('Laboratoire : ${p.laboratory}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  if (p.delegateName.isNotEmpty)
                    Text('Délégué : ${p.delegateName}', style: const TextStyle(fontSize: 12.5)),
                  Text('Date : $dtStr • Total : $totalBoxes boîte(s)', style: const TextStyle(fontSize: 12, color: AppColors.slateMedium)),
                ],
              ),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: p.items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (ctx, idx) {
                  final it = p.items[idx];
                  return Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                it.commercialName,
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: AppColors.slateDark),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (it.dci.isNotEmpty) it.dci,
                                  it.form,
                                  if (it.dosageOrConditionnement.isNotEmpty) it.dosageOrConditionnement,
                                ].join(' • '),
                                style: const TextStyle(fontSize: 11.5, color: AppColors.slateMedium),
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 8,
                                children: [
                                  Text(
                                    'Lot : ${it.batchNumber.isNotEmpty ? it.batchNumber : 'SANS-LOT'}',
                                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                                  ),
                                  InkWell(
                                    onTap: () => _editExpiry(it),
                                    child: Text(
                                      'Exp : ${StrictDateValidator.format(it.expiryDate)}${it.expiryMissingInPayload ? ' (à vérifier ✎)' : ' ✎'}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: it.expiryMissingInPayload ? Colors.orange.shade800 : AppColors.primaryBlue,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: AppColors.alertValidLight,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            '+${it.quantity}',
                            style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.alertValid, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Annuler'),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.alertValid,
            foregroundColor: Colors.white,
          ),
          onPressed: _saving ? null : _confirmImport,
          icon: _saving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.check_rounded),
          label: Text(_saving ? 'Import…' : 'Accepter ($totalBoxes)'),
        ),
      ],
    );
  }
}
