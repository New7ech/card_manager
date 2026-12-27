import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/account_identity.dart';
import '../core/services/org_paths.dart';
import '../core/services/organisation_service.dart';
import '../core/services/role_policy.dart';
import 'invitation_dialog.dart';

/// Onglet « Invitations » : seule façon de faire entrer un collègue dans
/// l'organisation. Le rôle est fixé par l'invitation.
class AdminInvitationsTab extends StatefulWidget {
  const AdminInvitationsTab({super.key});

  @override
  State<AdminInvitationsTab> createState() => _AdminInvitationsTabState();
}

class _AdminInvitationsTabState extends State<AdminInvitationsTab> {
  final OrgPaths _org = OrgPaths.current;
  late final _stream = _org.invitations
      .where('usedByUid', isNull: true)
      .limit(ReadLimits.invitations)
      .snapshots();

  AppRole _role = AppRole.user;
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e'), backgroundColor: Colors.red.shade800),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _run(() async {
    final invite = await OrganisationService.instance.invite(_role);
    if (mounted) await showInvitationDialog(context, invite);
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<AppRole>(
          initialValue: _role,
          decoration: const InputDecoration(labelText: 'Rôle de la personne'),
          items: [
            for (final role in AppRole.values)
              DropdownMenuItem(value: role, child: Text(role.label)),
          ],
          onChanged: (role) => setState(() => _role = role ?? _role),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy ? null : _create,
          icon: const Icon(Icons.person_add_alt),
          label: const Text('Créer une invitation'),
        ),
        const SizedBox(height: 24),
        const Text(
          'Invitations non utilisées',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _stream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Impossible de charger les invitations.');
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final docs = snapshot.data!.docs;
            if (docs.isEmpty) {
              return const Text('Aucune invitation en attente.');
            }
            return Column(children: [for (final doc in docs) _tile(doc)]);
          },
        ),
      ],
    );
  }

  Widget _tile(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final invite = InviteCode(orgId: _org.orgId, code: doc.id);
    final raw = doc.data()['expiresAt'];
    final expires = raw is Timestamp ? raw.toDate() : null;
    final expired = expires == null || expires.isBefore(DateTime.now());
    final role = AppRole.tryParse(doc.data()['role'] as String?);
    return Card(
      child: ListTile(
        title: Text(role?.label ?? 'Rôle inconnu'),
        subtitle: Text(
          expired
              ? 'Expirée'
              : 'Valable jusqu\'au ${expires.day.toString().padLeft(2, '0')}/'
                    '${expires.month.toString().padLeft(2, '0')}/${expires.year}',
        ),
        onTap: expired ? null : () => showInvitationDialog(context, invite),
        trailing: IconButton(
          tooltip: 'Annuler cette invitation',
          icon: const Icon(Icons.delete_outline),
          onPressed: _busy
              ? null
              : () => _run(
                  () => OrganisationService.instance.cancelInvitation(doc.id),
                ),
        ),
      ),
    );
  }
}
