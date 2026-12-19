import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/database/database_service.dart';
import '../../core/services/local_wifi_sync_service.dart';
import '../../core/services/medicines_catalog_service.dart';
import '../../core/services/supabase_sync_service.dart';
import '../../models/medicine.dart';
import '../../models/stock_alert_level.dart';
import 'medicine_detail_view.dart';
import 'stock_entry_view.dart';
import 'stock_exit_view.dart';
import 'widgets/add_batch_dialog.dart';
import 'widgets/add_boxes_dialog.dart';
import 'widgets/alert_badge.dart';
import 'widgets/camera_scanner_modal.dart';
import 'widgets/create_custom_medicine_dialog.dart';
import 'widgets/medicine_catalog_picker.dart';

/// Modes de tri rapide du stock
enum StockSortMode {
  alphabetical,
  expiry,
  laboratory,
}

/// Écran dédié à l'exploration, la recherche et le tri du stock du cabinet
class StockExplorerView extends StatefulWidget {
  final StockSortMode initialSort;
  final StockAlertLevel? initialAlertFilter;
  final MedicineSourceFilter initialSourceFilter;

  const StockExplorerView({
    super.key,
    this.initialSort = StockSortMode.alphabetical,
    this.initialAlertFilter,
    this.initialSourceFilter = MedicineSourceFilter.all,
  });

  @override
  State<StockExplorerView> createState() => _StockExplorerViewState();
}

class _StockExplorerViewState extends State<StockExplorerView> {
  final _searchController = TextEditingController();

  List<Medicine> _allMedicines = [];
  List<Medicine> _medicines = [];
  Map<String, int> _stats = {
    'totalMedicines': 0,
    'totalBoxes': 0,
    'countExpired': 0,
    'countWarning': 0,
    'countValid': 0,
  };

  late StockSortMode _sortMode;
  StockAlertLevel? _selectedFilter;
  late MedicineSourceFilter _sourceFilter;
  int _databaseCount = 0;
  int _manualCount = 0;
  bool _isLoading = true;
  StreamSubscription<SyncStatus>? _syncSub;
  StreamSubscription<WifiSyncStatus>? _wifiSyncSub;

  @override
  void initState() {
    super.initState();
    _sortMode = widget.initialSort;
    _selectedFilter = widget.initialAlertFilter;
    _sourceFilter = widget.initialSourceFilter;

    _syncSub = SupabaseSyncService.instance.onSyncStatusChanged.listen((status) {
      if (status == SyncStatus.synced && mounted) {
        _loadData();
      }
    });
    _wifiSyncSub = LocalWifiSyncService.instance.onSyncStatusChanged.listen((status) {
      if (status == WifiSyncStatus.synced && mounted) {
        _loadData();
      }
    });

    _loadData();
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    _wifiSyncSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    await MedicinesCatalogService.instance.loadCatalog();
    final allMeds = await DatabaseService.instance.getAllMedicines();

    int dbCount = 0;
    int manCount = 0;
    for (final m in allMeds) {
      final isOfficial = MedicinesCatalogService.instance.isOfficialMedicineSync(
        commercialName: m.commercialName,
        form: m.form,
        dosage: m.dosage,
      );
      if (isOfficial) {
        dbCount++;
      } else {
        manCount++;
      }
    }

    var meds = await DatabaseService.instance.getAllMedicines(
      searchQuery: _searchController.text,
      alertFilter: _selectedFilter,
    );

    if (_sourceFilter != MedicineSourceFilter.all) {
      meds = meds.where((m) {
        final isOfficial = MedicinesCatalogService.instance.isOfficialMedicineSync(
          commercialName: m.commercialName,
          form: m.form,
          dosage: m.dosage,
        );
        return _sourceFilter == MedicineSourceFilter.database ? isOfficial : !isOfficial;
      }).toList();
    }

    meds = _sortMedicines(meds);
    final stats = await DatabaseService.instance.getDashboardStats();

    if (mounted) {
      setState(() {
        _allMedicines = allMeds;
        _medicines = meds;
        _databaseCount = dbCount;
        _manualCount = manCount;
        _stats = stats;
        _isLoading = false;
      });
    }
  }

  List<Medicine> _sortMedicines(List<Medicine> list) {
    final sorted = List<Medicine>.from(list);
    switch (_sortMode) {
      case StockSortMode.alphabetical:
        sorted.sort(
          (a, b) => a.commercialName.toLowerCase().compareTo(b.commercialName.toLowerCase()),
        );
        break;
      case StockSortMode.expiry:
        sorted.sort((a, b) {
          final aDate = a.nextExpiringBatch?.expiryDate ?? DateTime(2100);
          final bDate = b.nextExpiringBatch?.expiryDate ?? DateTime(2100);
          final cmp = aDate.compareTo(bDate);
          if (cmp != 0) return cmp;
          return a.commercialName.toLowerCase().compareTo(b.commercialName.toLowerCase());
        });
        break;
      case StockSortMode.laboratory:
        sorted.sort((a, b) {
          final aLab = a.laboratory.trim().isEmpty ? 'zzz' : a.laboratory.trim().toLowerCase();
          final bLab = b.laboratory.trim().isEmpty ? 'zzz' : b.laboratory.trim().toLowerCase();
          final cmp = aLab.compareTo(bLab);
          if (cmp != 0) return cmp;
          return a.commercialName.toLowerCase().compareTo(b.commercialName.toLowerCase());
        });
        break;
    }
    return sorted;
  }

  void _showQuickScanDialog(String barcode) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.barcode_reader, color: AppColors.primaryBlue),
            SizedBox(width: 8),
            Text('Code scanné'),
          ],
        ),
        content: Text('Code détecté : $barcode\nQue souhaitez-vous effectuer ?'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => StockEntryView(initialBarcode: barcode)))
                  .then((_) => _loadData());
            },
            child: const Text('Entrée Réception'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primaryDark),
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const StockExitView()))
                  .then((_) => _loadData());
            },
            child: const Text('Sortie Patient (FEFO)'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.slateDark,
        elevation: 0.5,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Explorer le stock',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: AppColors.slateDark),
            ),
            Text(
              '${_allMedicines.length} référence${_allMedicines.length > 1 ? "s" : ""} • ${_stats["totalBoxes"] ?? 0} boîte${(_stats["totalBoxes"] ?? 0) > 1 ? "s" : ""}',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.primaryBlue),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_scanner_rounded, color: AppColors.primaryBlue),
            tooltip: 'Scanner caméra',
            onPressed: () async {
              final code = await CameraScannerModal.show(context);
              if (code != null && mounted) {
                _showQuickScanDialog(code);
              }
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: AppColors.slateDark),
            tooltip: 'Actualiser',
            onPressed: _loadData,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        color: AppColors.primaryBlue,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Boutons de tri rapide (A-Z, Péremption, Laboratoire)
                  Row(
                    children: [
                      Expanded(
                        child: _sortPill(
                          label: 'A-Z',
                          icon: Icons.sort_by_alpha_rounded,
                          selected: _sortMode == StockSortMode.alphabetical,
                          onTap: () {
                            setState(() {
                              _sortMode = StockSortMode.alphabetical;
                              _medicines = _sortMedicines(_medicines);
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _sortPill(
                          label: 'Péremption',
                          icon: Icons.calendar_today_outlined,
                          selected: _sortMode == StockSortMode.expiry,
                          onTap: () {
                            setState(() {
                              _sortMode = StockSortMode.expiry;
                              _medicines = _sortMedicines(_medicines);
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _sortPill(
                          label: 'Laboratoire',
                          icon: Icons.science_outlined,
                          selected: _sortMode == StockSortMode.laboratory,
                          onTap: () {
                            setState(() {
                              _sortMode = StockSortMode.laboratory;
                              _medicines = _sortMedicines(_medicines);
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Barre de recherche instantanée avec scanner intégré
                  TextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      hintText: 'Rechercher ou scanner (nom, DCI, lot)...',
                      hintStyle: const TextStyle(color: AppColors.slateMedium, fontSize: 13.5),
                      prefixIcon: const Icon(Icons.search_rounded, color: AppColors.primaryBlue),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_searchController.text.isNotEmpty)
                            IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 18, color: AppColors.slateMedium),
                              tooltip: 'Effacer la recherche',
                              onPressed: () {
                                _searchController.clear();
                                _loadData();
                              },
                            ),
                          Container(
                            margin: const EdgeInsets.only(right: 8),
                            decoration: BoxDecoration(
                              color: AppColors.primaryLight,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppColors.primaryAccent.withValues(alpha: 0.3)),
                            ),
                            child: IconButton(
                              icon: const Icon(Icons.qr_code_scanner_rounded, color: AppColors.primaryDark, size: 19),
                              tooltip: 'Scanner code-barres / QR',
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.all(6),
                              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                              onPressed: () async {
                                final code = await CameraScannerModal.show(context);
                                if (code != null && mounted) {
                                  _showQuickScanDialog(code);
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: Colors.grey.shade200),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: Colors.grey.shade200),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: AppColors.primaryBlue, width: 1.5),
                      ),
                    ),
                    onChanged: (_) => _loadData(),
                  ),
                  const SizedBox(height: 10),

                  // Filtre d'origine (Tous, Base de données, Ajoutés manuellement)
                  DropdownButtonFormField<MedicineSourceFilter>(
                    initialValue: _sourceFilter,
                    isExpanded: true,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.filter_list_rounded, color: AppColors.primaryBlue, size: 20),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade200),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade200),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppColors.primaryBlue, width: 1.5),
                      ),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: MedicineSourceFilter.all,
                        child: Text(
                          'Tous les médicaments (${_allMedicines.length})',
                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.slateDark),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: MedicineSourceFilter.database,
                        child: Text(
                          'Base de données ($_databaseCount)',
                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.primaryDark),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: MedicineSourceFilter.manual,
                        child: Text(
                          'Ajoutés manuellement ($_manualCount)',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Colors.amber.shade900),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() => _sourceFilter = val);
                        _loadData();
                      }
                    },
                  ),
                  const SizedBox(height: 10),

                  // Filtres d'état de péremption
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        _filterChip(
                          label: 'Tout (${_stats["totalBoxes"]} btes)',
                          isSelected: _selectedFilter == null,
                          color: AppColors.primaryBlue,
                          onTap: () {
                            setState(() => _selectedFilter = null);
                            _loadData();
                          },
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          label: 'Périmés (${_stats["countExpired"]})',
                          isSelected: _selectedFilter == StockAlertLevel.expired,
                          color: AppColors.alertExpired,
                          onTap: () {
                            setState(() => _selectedFilter = StockAlertLevel.expired);
                            _loadData();
                          },
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          label: 'Périme < 90j (${_stats["countWarning"]})',
                          isSelected: _selectedFilter == StockAlertLevel.warning,
                          color: AppColors.alertWarning,
                          onTap: () {
                            setState(() => _selectedFilter = StockAlertLevel.warning);
                            _loadData();
                          },
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          label: 'Valides (${_stats["countValid"]})',
                          isSelected: _selectedFilter == StockAlertLevel.valid,
                          color: AppColors.alertValid,
                          onTap: () {
                            setState(() => _selectedFilter = StockAlertLevel.valid);
                            _loadData();
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Échantillons en stock (${_medicines.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.slateDark,
                          ),
                        ),
                      ),
                      if (_selectedFilter != null ||
                          _sourceFilter != MedicineSourceFilter.all ||
                          _searchController.text.isNotEmpty)
                        TextButton(
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _selectedFilter = null;
                              _sourceFilter = MedicineSourceFilter.all;
                            });
                            _loadData();
                          },
                          child: const Text('Réinitialiser', style: TextStyle(fontSize: 12.5)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  if (_isLoading)
                    const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
                  else if (_medicines.isEmpty)
                    _buildEmptyState()
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxWidth >= 760) {
                          final cardWidth = (constraints.maxWidth - 14) / 2;
                          return Wrap(
                            spacing: 14,
                            runSpacing: 12,
                            children: _medicines.map((med) {
                              return SizedBox(
                                width: cardWidth,
                                child: _medicineCard(med, bottomMargin: 0),
                              );
                            }).toList(),
                          );
                        }
                        return ListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _medicines.length,
                          itemBuilder: (context, index) => _medicineCard(_medicines[index]),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sortPill({
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? const Color(0xFFEAF2FF) : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? const Color(0xFF93C5FD) : const Color(0xFFE2E8F0),
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected ? AppColors.primaryBlue : AppColors.slateMedium,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? AppColors.primaryDark : AppColors.slateDark,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final hasFilters = _searchController.text.isNotEmpty ||
        _selectedFilter != null ||
        _sourceFilter != MedicineSourceFilter.all;

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: Colors.blue.shade50, shape: BoxShape.circle),
              child: Icon(
                hasFilters ? Icons.search_off_rounded : Icons.inventory_2_outlined,
                size: 46,
                color: AppColors.primaryBlue,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              hasFilters ? 'Aucun résultat correspondant' : 'Aucun échantillon en stock',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16.5, color: AppColors.slateDark),
            ),
            const SizedBox(height: 6),
            Text(
              hasFilters
                  ? 'Aucun médicament ne correspond à vos filtres actuels. Modifiez votre recherche ou réinitialisez.'
                  : 'Scannez une boîte avec votre douchette USB ou caméra, ou enregistrez une réception de délégué.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.slateMedium, fontSize: 13),
            ),
            const SizedBox(height: 20),
            if (hasFilters)
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (_searchController.text.trim().isNotEmpty)
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primaryBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                      label: Text(
                        'Ajouter "${_searchController.text.trim()}" en stock',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      onPressed: () async {
                        final query = _searchController.text.trim();
                        final catalogMatches = await MedicinesCatalogService.instance.search(query);
                        if (!mounted) return;
                        CatalogMedicine? chosen;
                        if (catalogMatches.isNotEmpty) {
                          chosen = await MedicineCatalogPickerDialog.show(context, initialQuery: query);
                        } else {
                          chosen = await CreateCustomMedicineDialog.show(context, initialName: query);
                        }
                        if (chosen != null && mounted) {
                          Navigator.of(context)
                              .push(MaterialPageRoute(builder: (_) => StockEntryView(initialCatalogMedicine: chosen)))
                              .then((_) {
                            _searchController.clear();
                            _loadData();
                          });
                        }
                      },
                    ),
                  OutlinedButton(
                    onPressed: () {
                      _searchController.clear();
                      setState(() {
                        _selectedFilter = null;
                        _sourceFilter = MedicineSourceFilter.all;
                      });
                      _loadData();
                    },
                    child: const Text('Afficher tout le stock'),
                  ),
                ],
              )
            else
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  ElevatedButton.icon(
                    onPressed: () {
                      Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => const StockEntryView()))
                          .then((_) => _loadData());
                    },
                    icon: const Icon(Icons.add_rounded, color: Colors.white, size: 19),
                    label: const Text(
                      'Enregistrer une entrée',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13.5),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primaryBlue,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      elevation: 2,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final code = await CameraScannerModal.show(context);
                      if (code != null && mounted) {
                        _showQuickScanDialog(code);
                      }
                    },
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 19),
                    label: const Text(
                      'Scanner un code',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primaryBlue,
                      side: const BorderSide(color: AppColors.primaryBlue, width: 1.2),
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip({
    required String label,
    required bool isSelected,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: isSelected ? color : Colors.white,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isSelected ? color : const Color(0xFFE2E8F0),
              width: 1,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: color.withValues(alpha: 0.25),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: isSelected ? Colors.white : AppColors.slateDark,
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
            ),
          ),
        ),
      ),
    );
  }

  IconData _galenicIcon(String form, String packaging) {
    final text = '$form $packaging'.toLowerCase();
    if (text.contains('sirop') ||
        text.contains('flacon') ||
        text.contains('susp') ||
        text.contains('goutte') ||
        text.contains('collyre')) {
      return Icons.medication_liquid_rounded;
    }
    if (text.contains('inject') || text.contains('ampoule') || text.contains('seringue')) {
      return Icons.vaccines_rounded;
    }
    if (text.contains('crème') || text.contains('creme') || text.contains('pommade') || text.contains('tube') || text.contains('gel ')) {
      return Icons.healing_rounded;
    }
    return Icons.medication_rounded;
  }

  Widget _medicineCard(Medicine med, {double bottomMargin = 11}) {
    final nextBatch = med.nextExpiringBatch;
    final form = med.form.trim();
    final packaging = med.dosage.trim();
    final lab = med.laboratory.trim();
    final isManual = !MedicinesCatalogService.instance.isOfficialMedicineSync(
      commercialName: med.commercialName,
      form: med.form,
      dosage: med.dosage,
    );
    final levelColor = med.overallAlertLevel.color;

    return Container(
      margin: EdgeInsets.only(bottom: bottomMargin),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE6ECF5)),
        boxShadow: AppColors.softShadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => MedicineDetailView(medicine: med)))
                  .then((_) => _loadData());
            },
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(width: 4, color: levelColor),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(13, 13, 13, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: AppColors.primaryLight,
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: Icon(
                                  _galenicIcon(form, packaging),
                                  size: 20,
                                  color: AppColors.primaryBlue,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      med.commercialName,
                                      style: const TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.slateDark,
                                        letterSpacing: -0.2,
                                        height: 1.2,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    if (form.isNotEmpty || packaging.isNotEmpty || isManual || lab.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Wrap(
                                        spacing: 5,
                                        runSpacing: 4,
                                        children: [
                                          if (isManual)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                              decoration: BoxDecoration(
                                                color: AppColors.alertWarningLight,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: const Text(
                                                'Manuel',
                                                maxLines: 1,
                                                softWrap: false,
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: Color(0xFFB45309),
                                                ),
                                              ),
                                            ),
                                          if (form.isNotEmpty)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                              decoration: BoxDecoration(
                                                color: AppColors.primaryLight,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                form,
                                                maxLines: 1,
                                                softWrap: false,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.primaryDark,
                                                ),
                                              ),
                                            ),
                                          if (packaging.isNotEmpty)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                              decoration: BoxDecoration(
                                                color: AppColors.tealLight,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                packaging,
                                                maxLines: 1,
                                                softWrap: false,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: AppColors.tealPrimary,
                                                ),
                                              ),
                                            ),
                                          if (lab.isNotEmpty && _sortMode == StockSortMode.laboratory)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFF1F5F9),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                lab,
                                                maxLines: 1,
                                                softWrap: false,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.slateMedium,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              AlertBadge(level: med.overallAlertLevel, compact: true),
                            ],
                          ),
                          const SizedBox(height: 11),
                          const Divider(height: 1),
                          const SizedBox(height: 9),
                          Row(
                            children: [
                              Expanded(
                                child: nextBatch != null
                                    ? Row(
                                        children: [
                                          Icon(
                                            Icons.schedule_rounded,
                                            size: 15,
                                            color: nextBatch.alertLevel.color,
                                          ),
                                          const SizedBox(width: 5),
                                          Expanded(
                                            child: Text(
                                              'Exp : ${nextBatch.expiryDateFormatted} • Lot ${nextBatch.batchNumber}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: nextBatch.alertLevel.color,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      )
                                    : const Text(
                                        'Aucun lot actif',
                                        style: TextStyle(fontSize: 12, color: AppColors.slateMedium),
                                      ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppColors.primaryLight,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.inventory_2_rounded, size: 13.5, color: AppColors.primaryBlue),
                                    const SizedBox(width: 4),
                                    Text(
                                      '${med.totalStock} bte${med.totalStock > 1 ? "s" : ""}',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.primaryDark,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              InkWell(
                                onTap: () async {
                                  final updated = await AddBoxesDialog.show(context, medicine: med);
                                  if (updated == true) _loadData();
                                },
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
                                  decoration: BoxDecoration(
                                    color: AppColors.tealLight,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.add_circle_outline_rounded, size: 14, color: AppColors.tealPrimary),
                                      SizedBox(width: 4),
                                      Text(
                                        '+ Boîte',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.tealPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              InkWell(
                                onTap: () async {
                                  final updated = await AddBatchDialog.show(context, med);
                                  if (updated == true) _loadData();
                                },
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
                                  decoration: BoxDecoration(
                                    color: AppColors.primaryLight,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.add_rounded, size: 15, color: AppColors.primaryBlue),
                                      SizedBox(width: 3),
                                      Text(
                                        'Nouveau lot',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.primaryBlue,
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
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
