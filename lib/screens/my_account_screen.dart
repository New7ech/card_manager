import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/auth_service.dart';
import '../core/services/org_paths.dart';
import '../core/services/role_policy.dart';

/// « Mon compte » : organisation, mot de passe et email de récupération.
class MyAccountScreen extends StatefulWidget {
  const MyAccountScreen({super.key});

  @override
  State<MyAccountScreen> createState() => _MyAccountScreenState();
}

class _MyAccountScreenState extends State<MyAccountScreen> {
  final _user = AuthService.instance.currentUser;
  late final Future<DocumentSnapshot<Map<String, dynamic>>> _organisation =
      OrgPaths.current.organisation.get();

  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmation = TextEditingController();
  final _email = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_currentPassword, _newPassword, _confirmation, _email]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<AuthResult> Function() action) async {
    setState(() => _busy = true);
    final result = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    if (result.success) {
      for (final c in [_currentPassword, _newPassword, _confirmation, _email]) {
        c.clear();
      }
    }
    _message(result.message, isError: !result.success);
  }

  void _message(String text, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: isError ? Colors.red.shade800 : Colors.green.shade800,
      ),
    );
  }

  Future<void> _changePassword() async {
    if (_newPassword.text != _confirmation.text) {
      _message('Les deux mots de passe sont différents.', isError: true);
      return;
    }
    await _run(
      () => AuthService.instance.changePassword(
        _currentPassword.text,
        _newPassword.text,
      ),
    );
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Supprimer mon compte ?'),
        content: const Text(
          'Definitif : votre email, votre brouillon et votre acces sont '
          "effaces. Votre nom d'utilisateur reste sur les impressions deja "
          "tracees, jusqu'a la fin de leur duree de conservation.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade800),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // Conservés : cet écran disparaît avec la session.
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    final result = await AuthService.instance.deleteMyAccount(
      _currentPassword.text,
    );
    if (mounted) setState(() => _busy = false);
    if (result.success) navigator.popUntil((route) => route.isFirst);
    messenger.showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.success ? null : Colors.red.shade800,
      ),
    );
  }

  Widget _password(TextEditingController controller, String label) => TextField(
    controller: controller,
    obscureText: true,
    decoration: InputDecoration(labelText: label),
  );

  @override
  Widget build(BuildContext context) {
    final auth = AuthService.instance;
    final email = auth.accountEmail;
    const title = TextStyle(fontSize: 16, fontWeight: FontWeight.bold);
    return Scaffold(
      appBar: AppBar(title: const Text('Mon compte')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.apartment),
            title: FutureBuilder(
              future: _organisation,
              builder: (_, snapshot) => Text(
                '${snapshot.data?.data()?['name'] ?? _user?.orgId ?? ''}',
              ),
            ),
            subtitle: Text('Organisation : ${_user?.orgId ?? ''}'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.person_outline),
            title: Text(_user?.username ?? ''),
            subtitle: Text(
              AppRole.tryParse(_user?.role)?.label ?? 'Aucun rôle',
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.mail_outline),
            title: Text(email ?? 'Aucun email'),
            subtitle: Text(
              email == null
                  ? 'Sans email, un mot de passe oublié ne peut pas être '
                        'réinitialisé.'
                  : auth.accountEmailVerified
                  ? 'Adresse vérifiée'
                  : 'Adresse non vérifiée : ouvrez le lien reçu par email.',
            ),
          ),
          if (auth.hasPassword) ...[
            const Divider(height: 32),
            _password(_currentPassword, 'Mot de passe actuel'),
            const SizedBox(height: 24),
            const Text('Changer le mot de passe', style: title),
            _password(_newPassword, 'Nouveau mot de passe'),
            _password(_confirmation, 'Confirmer le nouveau mot de passe'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _changePassword,
              child: const Text('Changer le mot de passe'),
            ),
            const SizedBox(height: 24),
            Text(
              email == null ? 'Ajouter un email' : "Changer d'email",
              style: title,
            ),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Nouvel email'),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => _run(
                      () =>
                          auth.changeEmail(_currentPassword.text, _email.text),
                    ),
              child: const Text('Envoyer le lien de vérification'),
            ),
          ],
          const Divider(height: 48),
          const Text('Supprimer mon compte', style: title),
          Text(
            _user?.role == AppRole.admin.value
                ? "Un autre administrateur doit d'abord changer votre rôle : "
                      "l'organisation garde toujours un administrateur."
                : auth.hasPassword
                ? 'Saisissez votre mot de passe actuel en haut de cette page.'
                : 'Google vous demandera de confirmer votre identité.',
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red.shade800,
            ),
            onPressed: _busy || _user?.role == AppRole.admin.value
                ? null
                : _deleteAccount,
            child: const Text('Supprimer mon compte'),
          ),
        ],
      ),
    );
  }
}
