import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/auto_backup_service.dart';
import '../../core/services/backup/backup_storage_interface.dart';

/// Boîte de dialogue de configuration et de gestion des sauvegardes automatiques
class AutoBackupDialog extends StatefulWidget {
  final bool isFirstLaunch;

  const AutoBackupDialog({super.key, this.isFirstLaunch = false});

  static Future<void> show(BuildContext context, {bool isFirstLaunch = false}) {
    return showDialog(
      context: context,
      barrierDismissible: !isFirstLaunch,
      builder: (_) => AutoBackupDialog(isFirstLaunch: isFirstLaunch),
    );
  }

  @override
  State<AutoBackupDialog> createState() => _AutoBackupDialogState();
}

class _AutoBackupDialogState extends State<AutoBackupDialog> {
  List<BackupFileInfo> _backups = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadBackups();
  }

  Future<void> _loadBackups() async {
    setState(() => _isLoading = true);
    try {
      final list = await AutoBackupService.instance.getExistingBackups();
      if (mounted) setState(() => _backups = list);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Dossier de sauvegarde inaccessible.')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentDir = AutoBackupService.instance.currentBackupDirectory;
    final isWeb = !AutoBackupService.instance.isFileSystemSupported;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // En-tête moderne et compact
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppColors.alertValidLight,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.shield_rounded, color: AppColors.alertValid, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.isFirstLaunch ? 'Sécurisation des données' : 'Sauvegardes auto',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: AppColors.slateDark,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          '5 versions max • rotation automatique',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: AppColors.slateMedium, fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                  if (!widget.isFirstLaunch)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      icon: const Icon(Icons.close_rounded, color: AppColors.slateMedium),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                ],
              ),
              const SizedBox(height: 14),

              // Bandeau d'information épuré
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primaryLight,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.info_outline_rounded, size: 18, color: AppColors.primaryBlue),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        widget.isFirstLaunch
                            ? 'Chaque opération de stock est archivée automatiquement. Choisissez le dossier de sauvegarde pour vos 5 dernières versions.'
                            : 'Votre stock est archivé automatiquement à chaque opération. Les 5 versions les plus récentes sont conservées.',
                        style: const TextStyle(fontSize: 12, color: AppColors.primaryDark, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Carte du dossier actuel
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: AppColors.slateLight),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.folder_rounded, size: 17, color: AppColors.primaryBlue),
                        const SizedBox(width: 7),
                        const Expanded(
                          child: Text(
                            'Emplacement de sauvegarde',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: AppColors.slateDark),
                          ),
                        ),
                        if (!isWeb)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () async {
                              final nav = Navigator.of(context);
                              final messenger = ScaffoldMessenger.of(context);
                              final changed = await AutoBackupService.instance.chooseBackupDirectory(context);
                              if (changed && mounted) {
                                messenger.showSnackBar(
                                  const SnackBar(
                                    content: Text('Dossier de sauvegarde mis à jour !'),
                                    backgroundColor: AppColors.alertValid,
                                  ),
                                );
                                if (widget.isFirstLaunch) {
                                  nav.pop();
                                } else {
                                  _loadBackups();
                                }
                              }
                            },
                            icon: const Icon(Icons.edit_location_alt_rounded, size: 15),
                            label: const Text('Modifier', maxLines: 1, softWrap: false, style: TextStyle(fontSize: 12)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      currentDir ?? 'Dossier sécurisé de l\'application',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.slateMedium,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Liste des sauvegardes actuelles
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Historique (${_backups.length}/5)',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: AppColors.slateDark),
                  ),
                  if (_isLoading)
                    const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ),
              const SizedBox(height: 8),

              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _backups.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.history_rounded, size: 38, color: Colors.grey.shade400),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'Aucune sauvegarde pour l\'instant.\nElle se déclenchera dès la première action.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 12, color: AppColors.slateMedium),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: _backups.length,
                            separatorBuilder: (context, index) => const SizedBox(height: 8),
                            itemBuilder: (context, index) {
                              final item = _backups[index];
                              final isLatest = index == 0;

                              return Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: isLatest ? AppColors.alertValidLight : Colors.white,
                                  borderRadius: BorderRadius.circular(13),
                                  border: Border.all(
                                    color: isLatest
                                        ? AppColors.alertValid.withValues(alpha: 0.35)
                                        : AppColors.slateLight,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: isLatest ? Colors.white : const Color(0xFFF1F5F9),
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      child: Icon(
                                        isLatest ? Icons.check_circle_rounded : Icons.history_rounded,
                                        color: isLatest ? AppColors.alertValid : AppColors.slateMedium,
                                        size: 18,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  item.formattedDate,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 12.5,
                                                    color: AppColors.slateDark,
                                                  ),
                                                ),
                                              ),
                                              if (isLatest) ...[
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: AppColors.alertValid,
                                                    borderRadius: BorderRadius.circular(6),
                                                  ),
                                                  child: const Text(
                                                    'RÉCENTE',
                                                    maxLines: 1,
                                                    softWrap: false,
                                                    style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 9,
                                                      fontWeight: FontWeight.w800,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${item.formattedSize} • ${item.filename}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 11, color: AppColors.slateMedium),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    InkWell(
                                      onTap: () => _confirmRestore(item),
                                      borderRadius: BorderRadius.circular(8),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: AppColors.primaryBlue.withValues(alpha: 0.3)),
                                        ),
                                        child: const Text(
                                          'Restaurer',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.primaryBlue,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
              ),
              const SizedBox(height: 14),

              // Actions du bas propres (empilées sur mobile pour éviter TOUTE coupure de mot)
              if (widget.isFirstLaunch)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primaryBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () async {
                        final nav = Navigator.of(context);
                        final ok = await AutoBackupService.instance.chooseBackupDirectory(context);
                        if (ok && mounted) {
                          nav.pop();
                        }
                      },
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text('Choisir mon dossier', maxLines: 1, softWrap: false),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () async {
                        final nav = Navigator.of(context);
                        final service = AutoBackupService.instance;
                        await service.acceptDefaultBackupDirectory();
                        unawaited(service.triggerAutoBackup());
                        if (mounted) nav.pop();
                      },
                      child: const Text('Utiliser le dossier par défaut', maxLines: 1, softWrap: false),
                    ),
                  ],
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primaryBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final saved = await AutoBackupService.instance.triggerAutoBackup();
                        if (!mounted) return;
                        if (saved) await _loadBackups();
                        if (mounted) {
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text(saved
                                  ? 'Sauvegarde enregistrée.'
                                  : 'Sauvegarde non enregistrée. Réessayez ou utilisez l’export JSON.'),
                              backgroundColor: saved ? AppColors.alertValid : AppColors.alertExpired,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.save_rounded, size: 18),
                      label: const Text('Sauvegarder maintenant', maxLines: 1, softWrap: false),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.slateDark,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Fermer', maxLines: 1, softWrap: false),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmRestore(BackupFileInfo item) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.alertWarning),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Restaurer la sauvegarde ?',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: Text(
          'Voulez-vous restaurer les données sauvegardées le ${item.formattedDate} ?\n\n'
          'Le stock actuel sera remplacé par le contenu de cette sauvegarde.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annuler')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primaryBlue),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Oui, restaurer', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      final nav = Navigator.of(context);
      final messenger = ScaffoldMessenger.of(context);
      try {
        final success = await AutoBackupService.instance.restoreBackup(item);
        if (mounted) {
          if (success) {
            nav.pop();
            messenger.showSnackBar(
              SnackBar(
                content: Text('Sauvegarde du ${item.formattedDate} restaurée avec succès !'),
                backgroundColor: AppColors.alertValid,
              ),
            );
          } else {
            messenger.showSnackBar(
              const SnackBar(
                content: Text('Échec de la restauration de la sauvegarde.'),
                backgroundColor: AppColors.alertExpired,
              ),
            );
          }
        }
      } on StateError catch (e) {
        if (mounted) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(e.message.toString()),
              backgroundColor: AppColors.alertExpired,
            ),
          );
        }
      }
    }
  }
}
