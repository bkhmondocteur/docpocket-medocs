import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/license_service.dart';
import '../../core/services/supabase_sync_service.dart';
import 'cabinet_account_dialog.dart';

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
      final connected = await CabinetAccountDialog.connect(
        context,
        role: 'doctor',
        cabinetId: cabinetId,
      );
      if (connected == null || !context.mounted) return;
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
    } catch (_) {
      if (mounted) setState(() => _message = 'Le serveur est indisponible.');
    } finally {
      if (mounted) setState(() => _busy = false);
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
              const Text('La secrétaire doit avoir confirmé son compte DocPocket avec cette adresse.'),
              const SizedBox(height: 12),
              TextField(controller: _name, enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Nom de la secrétaire')),
              const SizedBox(height: 8),
              TextField(controller: _email, enabled: !_busy,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'E-mail du compte DocPocket')),
              const SizedBox(height: 8),
              FilledButton(onPressed: _busy ? null : _grant, child: const Text('Autoriser l’accès')),
              if (_busy) const LinearProgressIndicator(),
              if (_message != null) Text(_message!),
              for (final secretary in _secretaries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(secretary['display_name'] as String),
                  subtitle: Text(secretary['email'] as String? ?? ''),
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
