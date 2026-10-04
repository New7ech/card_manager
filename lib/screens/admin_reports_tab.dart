import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/auth_service.dart';
import '../core/services/batch_service.dart';
import '../core/services/database_service.dart';
import '../core/services/role_policy.dart';

/// Onglet « Rapports » du panneau admin : destinataires autorisés (liste
/// centralisée) et suivi des envois, avec nouvelle tentative en cas d'échec.
/// Le token Telegram n'est jamais saisi ici : il vit dans Secret Manager.
class AdminReportsTab extends StatefulWidget {
  const AdminReportsTab({super.key});

  @override
  State<AdminReportsTab> createState() => _AdminReportsTabState();
}

class _AdminReportsTabState extends State<AdminReportsTab> {
  bool _isBusy = false;

  CollectionReference<Map<String, dynamic>> get _recipients =>
      FirebaseFirestore.instance.collection('report_recipients');

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Colors.red.shade800 : null,
        ),
      );
  }

  bool _ensureAdmin() {
    try {
      AuthService.instance.requirePermission(AppAction.administration);
      return true;
    } on AccessDeniedException catch (e) {
      _showSnackBar(e.message, isError: true);
      return false;
    }
  }

  Future<void> _logLocal(String details) =>
      DatabaseService.instance.logActivity(
        AuthService.instance.currentUser?.username ?? 'admin',
        'Config Rapports',
        details,
      );

  Future<void> _addRecipient() async {
    if (!_ensureAdmin()) return;
    final label = TextEditingController();
    final chatId = TextEditingController();
    var audit = true;
    var finalReport = true;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('Nouveau destinataire'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: label,
                maxLength: 60,
                decoration: const InputDecoration(labelText: 'Nom'),
              ),
              TextField(
                controller: chatId,
                decoration: const InputDecoration(
                  labelText: 'Chat ID Telegram',
                  hintText: 'Ex : -100123456789 ou @canal_interne',
                ),
              ),
              CheckboxListTile(
                value: audit,
                onChanged: (v) => setDialog(() => audit = v ?? false),
                title: const Text("Rapport d'audit (automatique)"),
                contentPadding: EdgeInsets.zero,
              ),
              CheckboxListTile(
                value: finalReport,
                onChanged: (v) => setDialog(() => finalReport = v ?? false),
                title: const Text('Rapport final (bouton)'),
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ajouter'),
            ),
          ],
        ),
      ),
    );
    final kinds = [if (audit) 'audit', if (finalReport) 'final'];
    final data = {
      'label': label.text.trim(),
      'chatId': chatId.text.trim(),
      'kinds': kinds,
      'active': true,
      'createdAt': FieldValue.serverTimestamp(),
    };
    label.dispose();
    chatId.dispose();
    if (saved != true) return;
    if (kinds.isEmpty || (data['label'] as String).isEmpty) {
      _showSnackBar('Nom et type de rapport obligatoires.', isError: true);
      return;
    }
    try {
      await _recipients.add(data);
      await _logLocal('Destinataire ajoute : ${data['label']}');
      _showSnackBar('Destinataire ajoute.');
    } catch (_) {
      _showSnackBar(
        'Ajout refuse : verifiez le chat ID (nombre ou @canal).',
        isError: true,
      );
    }
  }

  Future<void> _toggleRecipient(String id, String label, bool active) async {
    if (!_ensureAdmin()) return;
    try {
      await _recipients.doc(id).update({
        'active': active,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      await _logLocal(
        'Destinataire ${active ? 'active' : 'desactive'} : $label',
      );
    } catch (_) {
      _showSnackBar('Modification impossible.', isError: true);
    }
  }

  Future<void> _deleteRecipient(String id, String label) async {
    if (!_ensureAdmin()) return;
    try {
      await _recipients.doc(id).delete();
      await _logLocal('Destinataire supprime : $label');
    } catch (_) {
      _showSnackBar('Suppression impossible.', isError: true);
    }
  }

  Future<void> _retry(String batchId, String kind) async {
    if (!_ensureAdmin()) return;
    setState(() => _isBusy = true);
    try {
      final message = await BatchService.instance.sendReport(
        batchId,
        kind: kind,
      );
      _showSnackBar(message);
    } on BatchException catch (e) {
      _showSnackBar(e.message, isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.blue.shade50,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.shade100),
          ),
          child: const Text(
            "Les rapports sont envoyes par le serveur. Le token du bot n'est "
            "jamais stocke dans l'application ni dans la base : il est "
            'enregistre dans Secret Manager (TELEGRAM_BOT_TOKEN). Les '
            "rapports ne contiennent ni photo, ni PDF, ni nom d'etudiant.",
            style: TextStyle(fontSize: 12),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Destinataires autorises',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            IconButton(
              tooltip: 'Ajouter un destinataire',
              icon: const Icon(Icons.person_add_alt_1),
              onPressed: _addRecipient,
            ),
          ],
        ),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _recipients.snapshots(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Impossible de charger les destinataires.');
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final docs = snapshot.data!.docs;
            if (docs.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  "Aucun destinataire : les rapports d'audit seront "
                  'journalises en echec tant que la liste est vide.',
                ),
              );
            }
            return Column(
              children: [
                for (final doc in docs)
                  Card(
                    child: SwitchListTile(
                      value: doc.data()['active'] == true,
                      onChanged: (v) => _toggleRecipient(
                        doc.id,
                        doc.data()['label']?.toString() ?? '',
                        v,
                      ),
                      title: Text(doc.data()['label']?.toString() ?? ''),
                      subtitle: Text(
                        '${doc.data()['chatId']} · '
                        '${(doc.data()['kinds'] as List? ?? []).join(', ')}',
                      ),
                      secondary: IconButton(
                        tooltip: 'Supprimer',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _deleteRecipient(
                          doc.id,
                          doc.data()['label']?.toString() ?? '',
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 24),
        const Text(
          'Envois recents',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance
              .collection('report_dispatches')
              .orderBy('updatedAt', descending: true)
              .limit(30)
              .snapshots(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Impossible de charger les envois.');
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final docs = snapshot.data!.docs;
            if (docs.isEmpty) return const Text('Aucun envoi.');
            return Column(
              children: [for (final doc in docs) _buildDispatch(doc.data())],
            );
          },
        ),
      ],
    );
  }

  Widget _buildDispatch(Map<String, dynamic> data) {
    final status = data['status']?.toString() ?? '';
    final kind = data['kind']?.toString() ?? '';
    final batchId = data['batchId'] as String?;
    final failed = status == 'failed';
    final color = switch (status) {
      'sent' => Colors.green.shade700,
      'failed' => Colors.red.shade700,
      _ => Colors.orange.shade700,
    };
    return Card(
      child: ListTile(
        leading: Icon(
          failed ? Icons.error_outline : Icons.mark_email_read_outlined,
          color: color,
        ),
        title: Text(
          '${kind == 'audit' ? 'Audit' : 'Rapport final'}'
          '${batchId == null ? ' (compte)' : ' · lot $batchId'}',
        ),
        subtitle: Text(
          '${switch (status) {
            'sent' => 'Envoye',
            'failed' => 'ECHEC',
            _ => 'En cours',
          }} · tentatives : ${data['attempts'] ?? 0}'
          '${failed ? '\n${data['lastError'] ?? ''}' : ''}',
          style: TextStyle(color: failed ? color : null),
        ),
        trailing: failed && batchId != null
            ? TextButton(
                onPressed: _isBusy ? null : () => _retry(batchId, kind),
                child: const Text('Reessayer'),
              )
            : null,
      ),
    );
  }
}
