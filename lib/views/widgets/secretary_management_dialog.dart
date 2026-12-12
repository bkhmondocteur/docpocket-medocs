import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/license_service.dart';
import '../../core/services/supabase_sync_service.dart';

class SecretaryManagementDialog extends StatefulWidget {
  const SecretaryManagementDialog({super.key});

  static Future<void> show(BuildContext context) async {
    final licenses = LicenseService.instance;
    if (!licenses.isDoctor) return;
    final sync = SupabaseSyncService.instance;
    final cabinetId = licenses.activeCabinetId;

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
  final _name = TextEditingController();
  final _email = TextEditingController();
  List<Map<String, dynamic>> _secretaries = [];
  bool _busy = true;
  String? _message;
  String? _issuedKey;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _refresh() => _update();

  Future<void> _update([Future<void> Function()? action]) async {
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
      if (mounted) setState(() => _message = 'Le serveur est indisponible.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _issueKey() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 120) {
      setState(() => _message = 'Renseignez le nom de la secrétaire (120 caractères maximum).');
      return;
    }
    await _update(() async {
      final key = await _sync.issueSecretaryKey(name);
      if (mounted) {
        _name.clear();
        setState(() => _issuedKey = key);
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

  Future<void> _grant() async {
    final name = _name.text.trim();
    final email = _email.text.trim();
    if (name.isEmpty || !email.contains('@')) {
      setState(() => _message = 'Renseignez le nom et l’adresse du compte de la secrétaire.');
      return;
    }
    await _update(() async {
      await _sync.grantSecretary(email, name);
      if (mounted) {
        _name.clear();
        _email.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Accès secrétaires'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(controller: _name, enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Nom de la secrétaire')),
              const SizedBox(height: 8),
              FilledButton(onPressed: _busy ? null : _issueKey, child: const Text('Générer la clé secrétaire')),
              if (_issuedKey case final key?) ...[
                const SizedBox(height: 12),
                const Text('Copiez cette clé avant de fermer. Remettez-la uniquement à votre secrétaire.'),
                SelectableText(key),
                OutlinedButton.icon(
                  onPressed: () => _copyKey(key),
                  icon: const Icon(Icons.copy),
                  label: const Text('Copier la clé'),
                ),
              ],
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Autoriser un compte e-mail existant'),
                children: [
                  TextField(controller: _email, enabled: !_busy,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(labelText: 'E-mail du compte DocPocket')),
                  TextButton(onPressed: _busy ? null : _grant, child: const Text('Autoriser l’accès')),
                ],
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_message != null) Text(_message!),
              for (final secretary in _secretaries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(secretary['display_name'] as String),
                  subtitle: Text(secretary['email'] as String? ?? 'Accès par clé'),
                  trailing: IconButton(
                    tooltip: 'Révoquer l’accès',
                    onPressed: _busy
                        ? null
                        : () => _update(() => _sync.revokeSecretary(secretary['user_id'] as String)),
                    icon: const Icon(Icons.person_remove_outlined),
                  ),
                ),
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
