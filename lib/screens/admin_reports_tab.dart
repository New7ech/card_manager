import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/services/auth_service.dart';
import '../core/services/report_text.dart';

/// Onglet « Rapports » du panneau admin (formule gratuite, sans serveur) :
/// - rapport d'audit : créé automatiquement, dans la même transaction que la
///   confirmation d'un lot ;
/// - rapport final : publié par l'opérateur (« Envoyer le rapport »).
/// Les admins les lisent ici et peuvent les partager (Telegram, WhatsApp…)
/// depuis le téléphone. Aucun token n'est stocké nulle part.
class AdminReportsTab extends StatefulWidget {
  const AdminReportsTab({super.key});

  @override
  State<AdminReportsTab> createState() => _AdminReportsTabState();
}

class _AdminReportsTabState extends State<AdminReportsTab> {
  FirebaseFirestore get _db => FirebaseFirestore.instance;

  String get _myUid => AuthService.instance.currentUser?.id ?? '';

  DateTime? _date(dynamic value) => value is Timestamp ? value.toDate() : null;

  Future<String> _loadText(Map<String, dynamic> report) async {
    final batchId = report['batchId'] as String;
    final batchSnap = await _db.collection('batches').doc(batchId).get();
    final batch = batchSnap.data();
    if (batch == null) {
      return 'Lot $batchId introuvable (purge apres 4 mois ?).';
    }
    final events = await _db
        .collection('print_events')
        .where('batchId', isEqualTo: batchId)
        .get();
    return buildBatchReport(
      batchId: batchId,
      kind: report['kind'] as String? ?? 'audit',
      batch: batch,
      events: events.docs.map((d) => d.data()).toList(),
      createdAt: _date(batch['createdAt']),
      confirmedAt: _date(batch['confirmedAt']),
    );
  }

  Future<void> _open(String reportId, Map<String, dynamic> report) async {
    final seenBy = List<String>.from(report['seenBy'] as List? ?? []);
    if (!seenBy.contains(_myUid)) {
      _db
          .collection('reports')
          .doc(reportId)
          .update({
            'seenBy': FieldValue.arrayUnion([_myUid]),
          })
          .catchError((_) {});
    }
    final text = _loadText(report);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          report['kind'] == 'audit' ? "Rapport d'audit" : 'Rapport final',
        ),
        content: FutureBuilder<String>(
          future: text,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Rapport inaccessible (connexion requise).');
            }
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            return SingleChildScrollView(child: SelectableText(snapshot.data!));
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fermer'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.share),
            label: const Text('Partager'),
            onPressed: () async {
              final content = await text;
              await SharePlus.instance.share(ShareParams(text: content));
            },
          ),
        ],
      ),
    );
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
            "Un rapport d'audit est cree automatiquement a chaque impression "
            'confirmee ; le rapport final est publie par l\'operateur. '
            'Ouvrez un rapport pour le lire, puis « Partager » pour '
            "l'envoyer sur Telegram ou WhatsApp. Les rapports ne contiennent "
            "ni photo, ni PDF, ni nom d'etudiant.",
            style: TextStyle(fontSize: 12),
          ),
        ),
        const SizedBox(height: 16),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _db
              .collection('reports')
              .orderBy('createdAt', descending: true)
              .limit(50)
              .snapshots(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Impossible de charger les rapports.');
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final docs = snapshot.data!.docs;
            if (docs.isEmpty) return const Text('Aucun rapport.');
            return Column(
              children: [
                for (final doc in docs) _buildTile(doc.id, doc.data()),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildTile(String reportId, Map<String, dynamic> report) {
    final unread = !List<String>.from(
      report['seenBy'] as List? ?? [],
    ).contains(_myUid);
    final audit = report['kind'] == 'audit';
    final date = _date(report['createdAt']);
    return Card(
      child: ListTile(
        leading: Icon(
          audit ? Icons.verified_outlined : Icons.outgoing_mail,
          color: unread ? Theme.of(context).colorScheme.primary : Colors.grey,
        ),
        title: Text(
          '${audit ? 'Audit' : 'Rapport final'} · lot ${report['batchId']}',
          style: TextStyle(
            fontWeight: unread ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        subtitle: Text(
          '${report['ownerName'] ?? ''}'
          '${date == null ? '' : ' · ${date.day.toString().padLeft(2, '0')}/'
                    '${date.month.toString().padLeft(2, '0')}/${date.year}'}',
        ),
        trailing: unread
            ? const Icon(Icons.fiber_new, color: Colors.orange)
            : null,
        onTap: () => _open(reportId, report),
      ),
    );
  }
}
