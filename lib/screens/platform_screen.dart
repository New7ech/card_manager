import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/account_identity.dart';
import '../core/services/auth_service.dart';
import '../core/services/org_paths.dart';
import '../core/services/organisation_service.dart';
import 'invitation_dialog.dart';

/// Espace du super-admin : créer une organisation et inviter son admin. Il ne
/// donne accès à aucune donnée d'une organisation (règles Firestore).
class PlatformScreen extends StatefulWidget {
  const PlatformScreen({super.key});

  @override
  State<PlatformScreen> createState() => _PlatformScreenState();
}

class _PlatformScreenState extends State<PlatformScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _id = TextEditingController();
  late final _stream = RootPaths.organisations.orderBy('name').snapshots();
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _id.dispose();
    super.dispose();
  }

  Future<void> _run(Future<InviteCode> Function() action) async {
    setState(() => _busy = true);
    try {
      final invite = await action();
      if (mounted) await showInvitationDialog(context, invite);
    } on OrganisationException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: Colors.red.shade800,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (!_formKey.currentState!.validate()) return;
    await _run(() async {
      final invite = await OrganisationService.instance.create(
        orgId: _id.text.trim(),
        name: _name.text,
      );
      _name.clear();
      _id.clear();
      return invite;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Organisations'),
        actions: [
          IconButton(
            tooltip: 'Déconnexion',
            icon: const Icon(Icons.logout),
            onPressed: AuthService.instance.logout,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _name,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: "Nom de l'organisation",
                  ),
                  validator: (v) =>
                      v!.trim().isEmpty ? 'Saisissez un nom' : null,
                ),
                TextFormField(
                  controller: _id,
                  maxLength: 30,
                  decoration: const InputDecoration(
                    labelText: 'Identifiant (définitif)',
                    helperText: 'Minuscules, chiffres et tirets',
                  ),
                  validator: (v) => isOrgIdValid(v!.trim())
                      ? null
                      : 'De 3 à 30 minuscules, chiffres ou tirets',
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _busy ? null : _create,
                  child: const Text("Créer et inviter l'administrateur"),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _stream,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text('Impossible de charger les organisations.');
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final docs = snapshot.data!.docs;
              if (docs.isEmpty) return const Text('Aucune organisation.');
              return Column(
                children: [
                  for (final doc in docs)
                    Card(
                      child: ListTile(
                        title: Text('${doc.data()['name'] ?? doc.id}'),
                        subtitle: Text(doc.id),
                        trailing: IconButton(
                          tooltip: 'Inviter un administrateur',
                          icon: const Icon(Icons.person_add_alt),
                          onPressed: _busy
                              ? null
                              : () => _run(
                                  () => OrganisationService.instance
                                      .inviteAdmin(doc.id),
                                ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
