import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants/app_colors.dart';
import '../../core/services/license_service.dart';
import '../../core/services/local_wifi_sync_service.dart';
import '../../core/services/supabase_sync_service.dart';
import '../../models/cabinet_auth.dart';

class SecretaryManagementDialog extends StatefulWidget {
  const SecretaryManagementDialog({super.key});

  static Future<void> show(BuildContext context) async {
    final licenses = LicenseService.instance;
    if (!licenses.isDoctor) return;
    final sync = SupabaseSyncService.instance;
    final cabinetId = licenses.activeCabinetId;

    // En mode Wi-Fi pur, aucun contrôle Cloud n'est requis
    if (licenses.activeSyncMode == LicenseSyncMode.cloud) {
      Map<String, dynamic>? membership;
      try {
        membership = await sync.activeMembership();
      } catch (_) {}
      if (!context.mounted) return;
      if (membership?['role'] != 'doctor' || membership?['cabinet_id'] != cabinetId) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Activez votre licence dans Synchronisation Cloud.')),
        );
        return;
      }
    }

    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => const SecretaryManagementDialog(),
    );
  }

  @override
  State<SecretaryManagementDialog> createState() => _SecretaryManagementDialogState();
}

class _SecretaryManagementDialogState extends State<SecretaryManagementDialog> {
  final _sync = SupabaseSyncService.instance;
  final _licenses = LicenseService.instance;

  final _wifiName = TextEditingController();
  final _name = TextEditingController();
  final _email = TextEditingController();

  List<Map<String, dynamic>> _secretaries = [];
  bool _busy = false;
  String? _message;
  String? _issuedCloudKey;
  String? _issuedWifiKey;

  @override
  void initState() {
    super.initState();
    if (_licenses.allowsCloudSync) {
      _refreshCloud();
    }
  }

  @override
  void dispose() {
    _wifiName.dispose();
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _refreshCloud() => _updateCloud();

  Future<void> _updateCloud([Future<void> Function()? action]) async {
    if (!_licenses.allowsCloudSync) return;
    if (mounted) {
      setState(() {
        _busy = true;
        _message = null;
      });
    }
    try {
      if (action != null) await action();
      final rows = await _sync.listSecretaries();
      if (mounted) setState(() => _secretaries = rows);
    } on PostgrestException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on StateError catch (error) {
      if (mounted) setState(() => _message = error.message.toString());
    } catch (_) {
      if (mounted) setState(() => _message = 'Serveur Cloud indisponible.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _issueWifiKey() async {
    final name = _wifiName.text.trim();
    if (name.isEmpty || name.length > 120) {
      setState(() => _message = 'Renseignez le nom de la secrétaire (120 caractères max).');
      return;
    }
    try {
      final token = await _licenses.createWifiSecretaryKey(name);
      if (mounted) {
        _wifiName.clear();
        setState(() {
          _issuedWifiKey = token;
          _message = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _message = e is StateError ? e.message.toString() : '$e');
      }
    }
  }

  Future<void> _revokeWifiKey(String secId) async {
    await _licenses.revokeWifiSecretary(secId);
    await LocalWifiSyncService.instance.notifyLocalMutation(
      actionDescription: 'Révocation accès secrétaire Wi-Fi',
    );
    if (mounted) {
      setState(() => _message = 'Accès secrétaire Wi-Fi révoqué.');
    }
  }

  Future<void> _issueCloudKey() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 120) {
      setState(() => _message = 'Renseignez le nom de la secrétaire (120 caractères maximum).');
      return;
    }
    await _updateCloud(() async {
      final key = await _sync.issueSecretaryKey(name);
      if (mounted) {
        _name.clear();
        setState(() => _issuedCloudKey = key);
      }
    });
  }

  Future<void> _copyKey(String key) async {
    try {
      await Clipboard.setData(ClipboardData(text: key));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Clé copiée.')));
      }
    } catch (_) {
      if (mounted) setState(() => _message = 'Sélectionnez la clé pour la copier manuellement.');
    }
  }

  Future<void> _grantCloud() async {
    final name = _name.text.trim();
    final email = _email.text.trim();
    if (name.isEmpty || !email.contains('@')) {
      setState(() => _message = 'Renseignez le nom et l’adresse du compte de la secrétaire.');
      return;
    }
    await _updateCloud(() async {
      await _sync.grantSecretary(email, name);
      if (mounted) {
        _name.clear();
        _email.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final allowsWifi = _licenses.allowsWifiSync;
    final allowsCloud = _licenses.allowsCloudSync;
    final wifiList = _licenses.wifiDelegations;

    return AlertDialog(
      title: const Text('Accès secrétaires'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.primaryLight,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Cabinet : ${_licenses.activeCabinetId} • ${_licenses.activeSyncMode.label}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.primaryDark),
                ),
              ),

              if (allowsWifi) ...[
                const SizedBox(height: 14),
                const Text(
                  'Accès Wi-Fi local (sans Internet)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.tealPrimary),
                ),
                if (_licenses.isTrial) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Text(
                      'Version gratuite (3 mois) : 1 seule secrétaire Wi-Fi active autorisée '
                      '(${_licenses.activeWifiSecretaryCount}/1).',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Colors.amber.shade900),
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                TextField(
                  controller: _wifiName,
                  enabled: !(_licenses.isTrial && _licenses.activeWifiSecretaryCount >= 1),
                  decoration: const InputDecoration(labelText: 'Nom de la secrétaire (Wi-Fi)'),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: AppColors.tealPrimary),
                  onPressed: (_licenses.isTrial && _licenses.activeWifiSecretaryCount >= 1)
                      ? null
                      : _issueWifiKey,
                  icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                  label: Text(
                    (_licenses.isTrial && _licenses.activeWifiSecretaryCount >= 1)
                        ? 'Limite atteinte (1/1 en essai gratuit)'
                        : 'Générer clé Wi-Fi (DPW2)',
                  ),
                ),
                if (_issuedWifiKey case final wKey?) ...[
                  const SizedBox(height: 10),
                  const Text(
                    'Transmettez cette clé uniquement à votre secrétaire pour son appareil sur votre Wi-Fi :',
                    style: TextStyle(fontSize: 12, color: AppColors.slateMedium),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(wKey, style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace')),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    onPressed: () => _copyKey(wKey),
                    icon: const Icon(Icons.copy),
                    label: const Text('Copier la clé Wi-Fi'),
                  ),
                ],
                for (final sec in wifiList)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      sec.isActive ? Icons.wifi_rounded : Icons.block_rounded,
                      color: sec.isActive ? AppColors.tealPrimary : AppColors.alertExpired,
                      size: 20,
                    ),
                    title: Text(sec.secretaryName, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      sec.isActive ? 'Accès Wi-Fi actif (DPW2)' : 'Révoquée',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: sec.isActive ? AppColors.slateMedium : AppColors.alertExpired,
                      ),
                    ),
                    trailing: sec.isActive
                        ? IconButton(
                            tooltip: 'Révoquer l’accès Wi-Fi',
                            onPressed: () => _revokeWifiKey(sec.id),
                            icon: const Icon(Icons.person_remove_outlined, color: AppColors.alertExpired),
                          )
                        : null,
                  ),
              ],

              if (allowsCloud) ...[
                if (allowsWifi) const Divider(height: 24),
                const Text(
                  'Accès Cloud Supabase (Internet)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.primaryBlue),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _name,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Nom de la secrétaire'),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _busy ? null : _issueCloudKey,
                  child: const Text('Générer la clé Cloud (DPS2)'),
                ),
                if (_issuedCloudKey case final key?) ...[
                  const SizedBox(height: 12),
                  const Text('Copiez cette clé avant de fermer. Remettez-la uniquement à votre secrétaire.'),
                  SelectableText(key),
                  OutlinedButton.icon(
                    onPressed: () => _copyKey(key),
                    icon: const Icon(Icons.copy),
                    label: const Text('Copier la clé Cloud'),
                  ),
                ],
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Autoriser un compte e-mail existant'),
                  children: [
                    TextField(
                      controller: _email,
                      enabled: !_busy,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(labelText: 'E-mail du compte DocPocket'),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _grantCloud,
                      child: const Text('Autoriser l’accès'),
                    ),
                  ],
                ),
                if (_busy) const LinearProgressIndicator(),
                for (final secretary in _secretaries)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(secretary['display_name'] as String),
                    subtitle: Text(secretary['email'] as String? ?? 'Accès par clé'),
                    trailing: IconButton(
                      tooltip: 'Révoquer l’accès',
                      onPressed: _busy
                          ? null
                          : () => _updateCloud(() => _sync.revokeSecretary(secretary['user_id'] as String)),
                      icon: const Icon(Icons.person_remove_outlined),
                    ),
                  ),
              ],

              if (_message != null) ...[
                const SizedBox(height: 8),
                Text(_message!, style: const TextStyle(color: AppColors.alertExpired, fontSize: 12.5)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Fermer')),
      ],
    );
  }
}
