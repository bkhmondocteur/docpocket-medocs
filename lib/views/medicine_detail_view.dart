import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../models/medicine.dart';
import '../../models/stock_alert_level.dart';
import '../../models/stock_movement.dart';
import '../../core/database/database_service.dart';
import '../../core/parsers/gs1_datamatrix_parser.dart';
import '../../core/services/medicines_catalog_service.dart';
import 'widgets/alert_badge.dart';
import 'widgets/add_batch_dialog.dart';
import 'widgets/add_boxes_dialog.dart';
import 'widgets/camera_scanner_modal.dart';
import 'widgets/create_custom_medicine_dialog.dart';
import 'widgets/medicine_catalog_picker.dart';

/// Fiche détaillée du médicament avec historique des lots et des mouvements
class MedicineDetailView extends StatefulWidget {
  final Medicine medicine;

  const MedicineDetailView({super.key, required this.medicine});

  @override
  State<MedicineDetailView> createState() => _MedicineDetailViewState();
}

class _MedicineDetailViewState extends State<MedicineDetailView> {
  late Medicine _medicine;
  List<StockMovement> _movements = [];
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _medicine = widget.medicine;
    _loadHistory();
  }

  Future<void> _loadHistory({String? gtin}) async {
    setState(() => _isLoading = true);
    final targetGtin = gtin ?? _medicine.cipGtin;
    final moves = await DatabaseService.instance.getMovements(medicineId: _medicine.id);
    final updatedMed = await DatabaseService.instance.getMedicineByGtin(targetGtin);
    if (mounted) {
      setState(() {
        _movements = moves;
        if (updatedMed != null) _medicine = updatedMed;
        _isLoading = false;
      });
    }
  }

  Future<void> _deleteMedicine() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.redAccent, size: 28),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Supprimer du stock ?',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
              ),
            ),
          ],
        ),
        content: Text(
          'Voulez-vous vraiment supprimer "${_medicine.commercialName}" ?\n\n'
          'Attention : Cette action retirera définitivement ce médicament du stock, ainsi que tous ses lots (${_medicine.batches.length}) et l\'historique de ses mouvements (${_movements.length}).',
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Supprimer définitivement'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await DatabaseService.instance.deleteMedicine(_medicine.cipGtin);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Médicament "${_medicine.commercialName}" supprimé du stock.'),
            backgroundColor: Colors.red.shade700,
          ),
        );
        Navigator.of(context).pop(true);
      }
    }
  }

  Future<void> _editMedicine() async {
    final nameCtrl = TextEditingController(text: _medicine.commercialName);
    final gtinCtrl = TextEditingController(text: _medicine.cipGtin);
    final dciCtrl = TextEditingController(text: _medicine.dci);
    final formCtrl = TextEditingController(text: _medicine.form);
    final dosageCtrl = TextEditingController(text: _medicine.dosage);
    final labCtrl = TextEditingController(text: _medicine.laboratory);
    final formKey = GlobalKey<FormState>();
    String? gtinError;

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Row(
            children: [
              Icon(Icons.edit_note_rounded, color: AppColors.primaryBlue, size: 28),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Modifier le Médicament',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: nameCtrl,
                      textCapitalization: TextCapitalization.characters,
                      inputFormatters: [
                        UpperCaseTextFormatter(),
                      ],
                      decoration: InputDecoration(
                        labelText: 'Nom commercial (en MAJUSCULES) *',
                        prefixIcon: const Icon(Icons.medication_rounded, color: AppColors.primaryBlue),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Le nom commercial est requis' : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: gtinCtrl,
                      textCapitalization: TextCapitalization.characters,
                      onChanged: (_) {
                        if (gtinError != null) {
                          setDialogState(() => gtinError = null);
                        }
                      },
                      decoration: InputDecoration(
                        labelText: 'Code GTIN / CIP *',
                        hintText: 'Ex: 3400930001234',
                        errorText: gtinError,
                        prefixIcon: const Icon(Icons.qr_code_rounded, color: AppColors.primaryBlue),
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.qr_code_scanner_rounded, color: AppColors.primaryBlue),
                          tooltip: 'Scanner un code-barres / QR',
                          onPressed: () async {
                            final scanned = await CameraScannerModal.show(ctx);
                            if (scanned != null && scanned.trim().isNotEmpty) {
                              final parsed = Gs1DataMatrixParser.parse(scanned);
                              final code = (parsed.gtin ?? scanned).trim();
                              setDialogState(() {
                                gtinCtrl.text = code;
                                gtinError = null;
                              });
                            }
                          },
                        ),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Le code GTIN / CIP est requis' : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: dciCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(
                        labelText: 'DCI (Principe actif)',
                        prefixIcon: const Icon(Icons.science_outlined, color: AppColors.primaryBlue),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: formCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(
                        labelText: 'Forme galénique (ex: Comprimé, Sirop)',
                        prefixIcon: const Icon(Icons.category_outlined, color: AppColors.primaryBlue),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: dosageCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(
                        labelText: 'Conditionnement / Dosage (ex: Boîte de 30)',
                        prefixIcon: const Icon(Icons.inventory_2_outlined, color: AppColors.primaryBlue),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: labCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(
                        labelText: 'Laboratoire fabricant',
                        prefixIcon: const Icon(Icons.business_outlined, color: AppColors.primaryBlue),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Annuler'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryBlue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              icon: const Icon(Icons.check_rounded, size: 18),
              label: const Text('Enregistrer'),
              onPressed: () async {
                if (!(formKey.currentState?.validate() ?? false)) return;
                final candidateGtin = gtinCtrl.text.trim();
                if (candidateGtin != _medicine.cipGtin) {
                  final existingCollision = await DatabaseService.instance.getMedicineByGtin(candidateGtin);
                  if (existingCollision != null) {
                    setDialogState(() {
                      gtinError = 'Déjà utilisé pour ${existingCollision.commercialName}';
                    });
                    return;
                  }
                }
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              },
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      final newName = nameCtrl.text.trim().toUpperCase();
      final newGtin = gtinCtrl.text.trim();
      final newDci = dciCtrl.text.trim();
      final newForm = formCtrl.text.trim();
      final newDosage = dosageCtrl.text.trim();
      final newLab = labCtrl.text.trim();

      try {
        await DatabaseService.instance.updateMedicineInfo(
          cipGtin: _medicine.cipGtin,
          newCipGtin: newGtin,
          commercialName: newName,
          dci: newDci,
          form: newForm,
          dosage: newDosage,
          laboratory: newLab,
        );

        // Si présent dans le catalogue personnalisé, synchroniser également
        final customMeds = await MedicinesCatalogService.instance.getCustomMedicines();
        final matchInCatalog = customMeds.cast<CatalogMedicine?>().firstWhere(
          (m) =>
              m != null &&
              (m.cleanCommercialName.toLowerCase() == _medicine.commercialName.toLowerCase() ||
               m.cleanCommercialName.toLowerCase() == newName.toLowerCase()),
          orElse: () => null,
        );
        if (matchInCatalog != null) {
          await MedicinesCatalogService.instance.updateCustomMedicine(
            originalMedicine: matchInCatalog,
            commercialName: newName,
            dci: newDci,
            form: newForm,
            packagingOrVolume: newDosage,
            laboratory: newLab,
            therapeuticClass: _medicine.therapeuticClass,
          );
        }

        await _loadHistory(gtin: newGtin);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Informations du médicament mises à jour avec succès.'),
              backgroundColor: AppColors.alertValid,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(e.toString().replaceAll('Exception: ', '')),
              backgroundColor: AppColors.alertExpired,
            ),
          );
        }
      }
    }

    nameCtrl.dispose();
    gtinCtrl.dispose();
    dciCtrl.dispose();
    formCtrl.dispose();
    dosageCtrl.dispose();
    labCtrl.dispose();
  }

  Future<void> _swapToCatalogMedicine() async {
    final words = _medicine.commercialName.trim().split(RegExp(r'\s+'));
    final initialSearch = (words.isNotEmpty && words.first.length >= 3)
        ? words.first
        : _medicine.commercialName.trim();

    final chosen = await MedicineCatalogPickerDialog.show(
      context,
      initialQuery: initialSearch,
      initialSourceFilter: MedicineSourceFilter.database,
    );
    if (chosen == null || !mounted) return;

    final existingTarget = await DatabaseService.instance.findExistingMedicineForCatalog(
      chosen,
      excludeCipGtin: _medicine.cipGtin,
    );
    if (!mounted) return;

    bool transferBarcode = existingTarget == null ||
        existingTarget.cipGtin.startsWith('CODE_') ||
        RegExp(r'^17\d{11}$').hasMatch(existingTarget.cipGtin);

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Row(
            children: [
              Icon(Icons.swap_horiz_rounded, color: AppColors.primaryBlue, size: 28),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Permuter vers la base ?',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Fiche actuelle (sera supprimée) :',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.red.shade800),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _medicine.commercialName,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5, color: AppColors.slateDark),
                        ),
                        Text(
                          '${_medicine.totalStock} boîte(s) • ${_medicine.batches.length} lot(s) • Code : ${_medicine.cipGtin}',
                          style: const TextStyle(fontSize: 12, color: AppColors.slateMedium),
                        ),
                      ],
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: Center(
                      child: Icon(Icons.arrow_downward_rounded, color: AppColors.primaryBlue, size: 22),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.green.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Destination (Base officielle) :',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.green.shade800),
                              ),
                            ),
                            if (existingTarget != null)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.blue.shade50,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: Colors.blue.shade200),
                                ),
                                child: Text(
                                  'Fusion avec stock existant',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blue.shade900),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          chosen.cleanDisplayLabel,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5, color: AppColors.slateDark),
                        ),
                        if (chosen.dci.isNotEmpty || chosen.laboratory.isNotEmpty)
                          Text(
                            '${chosen.dci}${chosen.laboratory.isNotEmpty ? " • ${chosen.laboratory}" : ""}',
                            style: const TextStyle(fontSize: 12, color: AppColors.slateMedium),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Les quantités, numéros de lot, dates de péremption et l’historique seront transférés automatiquement.',
                    style: TextStyle(fontSize: 12.5, color: AppColors.slateMedium),
                  ),
                  if (existingTarget != null && existingTarget.cipGtin != _medicine.cipGtin) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Code-barres / GTIN à conserver :',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: AppColors.slateDark),
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () => setDialogState(() => transferBarcode = true),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(
                              transferBarcode ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                              color: transferBarcode ? AppColors.primaryBlue : AppColors.slateMedium,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Transférer celui de la fiche actuelle (${_medicine.cipGtin})',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: () => setDialogState(() => transferBarcode = false),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(
                              !transferBarcode ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                              color: !transferBarcode ? AppColors.primaryBlue : AppColors.slateMedium,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Garder celui de la fiche existante (${existingTarget.cipGtin})',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Annuler'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryBlue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              icon: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: const Text('Permuter'),
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      final result = await DatabaseService.instance.swapMedicineToCatalog(
        sourceCipGtin: _medicine.cipGtin,
        targetCatalog: chosen,
        transferBarcodeToExisting: transferBarcode,
      );
      _medicine = result;
      await _loadHistory(gtin: result.cipGtin);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Médicament permuté vers "${result.commercialName}" avec succès !'),
            backgroundColor: AppColors.alertValid,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', '')),
            backgroundColor: AppColors.alertExpired,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(_medicine.commercialName, style: const TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: AppColors.primaryBlue,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.swap_horiz_rounded),
            tooltip: 'Permuter vers un médicament de la base',
            onPressed: _swapToCatalogMedicine,
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Modifier ce médicament',
            onPressed: _editMedicine,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: 'Supprimer du stock',
            onPressed: _deleteMedicine,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Carte Résumé Médicament
                      Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFFE6ECF5)),
                          boxShadow: AppColors.softShadow,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${_medicine.commercialName} ${_medicine.dosage}'.trim(),
                                      style: const TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.slateDark,
                                        letterSpacing: -0.3,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  AlertBadge(level: _medicine.overallAlertLevel),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'DCI : ${_medicine.dci.isEmpty ? "-" : _medicine.dci}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: AppColors.primaryBlue,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const Divider(height: 24),
                              _infoRow('Forme galénique', _medicine.form),
                              _infoRow('Classe thérapeutique', _medicine.therapeuticClass),
                              _infoRow('Laboratoire fabricant', _medicine.laboratory),
                              _infoRow('Code GTIN / CIP', _medicine.cipGtin),
                              const Divider(height: 24),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'Total en Stock :',
                                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.slateDark),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: AppColors.primaryLight,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      '${_medicine.totalStock} boîte${_medicine.totalStock > 1 ? "s" : ""}',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.primaryDark,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  onPressed: _swapToCatalogMedicine,
                                  icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                                  label: const Text(
                                    'Permuter vers la base officielle',
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.primaryBlue,
                                    side: BorderSide(color: AppColors.primaryBlue.withValues(alpha: 0.45)),
                                    padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  const SizedBox(height: 20),

                  // Liste des Lots avec bouton d'ajout de lot
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Lots & Péremptions',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: AppColors.slateDark,
                        ),
                      ),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primaryBlue,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        onPressed: () async {
                          final res = await AddBatchDialog.show(context, _medicine);
                          if (res == true) _loadHistory();
                        },
                        icon: const Icon(Icons.add_rounded, size: 16),
                        label: const Text('Nouveau lot', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_medicine.batches.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('Aucun lot enregistré pour ce médicament.'),
                      ),
                    )
                  else
                    ..._medicine.fefoOrderedBatches.map((batch) {
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          child: Row(
                            children: [
                              CircleAvatar(
                                backgroundColor: batch.alertLevel.backgroundColor,
                                child: Icon(batch.alertLevel.icon, color: batch.alertLevel.color),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Text(
                                          'Lot : ${batch.batchNumber}',
                                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                        ),
                                        const SizedBox(width: 6),
                                        AlertBadge(level: batch.alertLevel, compact: true),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      'Péremption : ${batch.expiryDateFormatted} '
                                      '(${batch.remainingDays > 0 ? "dans ${batch.remainingDays}j" : "PÉRIMÉ"})',
                                      style: TextStyle(fontSize: 12, color: batch.alertLevel.color),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '${batch.quantity} boîte(s)',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                  ),
                                  const SizedBox(height: 4),
                                  InkWell(
                                    onTap: () async {
                                      final res = await AddBoxesDialog.show(
                                        context,
                                        medicine: _medicine,
                                        targetBatch: batch,
                                      );
                                      if (res == true) _loadHistory();
                                    },
                                    borderRadius: BorderRadius.circular(6),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: Colors.teal.shade50,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(color: Colors.teal.shade300, width: 0.8),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.add_circle_outline_rounded, size: 13, color: Colors.teal.shade800),
                                          const SizedBox(width: 3),
                                          Text(
                                            'Ajouter boîte',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.teal.shade900,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  const SizedBox(height: 20),

                  // Historique des Mouvements
                  const Text(
                    'Historique de Traçabilité',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: AppColors.slateDark,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_movements.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('Aucun mouvement enregistré pour le moment.'),
                      ),
                    )
                  else
                    ListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _movements.length,
                      itemBuilder: (context, idx) {
                        final mov = _movements[idx];
                        final isEntry = mov.type == MovementType.entry;

                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: isEntry ? AppColors.alertValidLight : AppColors.primaryLight,
                              child: Icon(
                                isEntry ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                                color: isEntry ? AppColors.alertValid : AppColors.primaryDark,
                              ),
                            ),
                            title: Text(
                              '${mov.type.label} : ${mov.quantity} boîte(s)',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: Text(
                              'Date : ${mov.movementDateFormatted}'
                              '${mov.patientIdentifier != null ? " • Patient : ${mov.patientIdentifier}" : ""}'
                              '${mov.note != null ? " • ${mov.note}" : ""}',
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
                ),
              ),
            ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: AppColors.slateMedium, fontSize: 13.5)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value.isEmpty ? '-' : value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w600, color: AppColors.slateDark, fontSize: 13.5),
            ),
          ),
        ],
      ),
    );
  }
}
