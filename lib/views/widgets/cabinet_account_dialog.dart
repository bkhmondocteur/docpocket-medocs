import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_sync_service.dart';

class CabinetAccountDialog extends StatefulWidget {
  const CabinetAccountDialog._({required this.role, this.cabinetId});

  final String role;
  final String? cabinetId;

  static Future<Map<String, dynamic>?> connect(
    BuildContext context, {
    required String role,
    String? cabinetId,
  }) {
    return showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CabinetAccountDialog._(role: role, cabinetId: cabinetId),
    );
  }

  @override
  State<CabinetAccountDialog> createState() => _CabinetAccountDialogState();
}

class _CabinetAccountDialogState extends State<CabinetAccountDialog> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit({required bool register}) async {
    final email = _email.text.trim();
    final password = _password.text;
    if (!email.contains('@') || password.isEmpty) {
      setState(() => _message = 'Renseignez votre adresse e-mail et votre mot de passe.');
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final service = SupabaseSyncService.instance;
      if (register) {
        await service.registerAccount(email, password);
        if (mounted) {
          setState(() {
            _message = 'Confirmez votre adresse depuis votre messagerie, puis connectez-vous. '
                'Le médecin ou l’administrateur doit ensuite autoriser ce compte.';
          });
        }
      } else {
        final membership = await service.connectAccount(
          email: email,
          password: password,
          role: widget.role,
          cabinetId: widget.cabinetId,
        );
        if (mounted) Navigator.of(context).pop(membership);
      }
    } on AuthException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on StateError catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) setState(() => _message = 'Connexion indisponible. Réessayez dans un instant.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Compte DocPocket'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _email,
                enabled: !_busy,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(labelText: 'Adresse e-mail'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                decoration: const InputDecoration(labelText: 'Mot de passe'),
              ),
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(_message!),
              ],
              if (_busy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _submit(register: true),
            child: const Text('Créer le compte'),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _submit(register: false),
            child: const Text('Se connecter'),
          ),
        ],
      ),
    );
  }
}
