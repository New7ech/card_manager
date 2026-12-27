import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/admin_actions.dart';
import '../core/services/auth_service.dart';
import '../core/services/batch_backend.dart';
import '../core/services/batch_state.dart';
import '../core/services/card_identifier.dart';
import '../core/services/org_paths.dart';
import '../core/services/role_policy.dart';
import 'reason_dialog.dart';

/// Onglet « Contrôle » du panneau admin :
/// - réimpressions à approuver, si l'organisation l'exige ;
/// - PDF sortis de l'application dont l'impression n'est pas prouvée.
class AdminControlTab extends StatefulWidget {
  const AdminControlTab({super.key});

  @override
  State<AdminControlTab> createState() => _AdminControlTabState();
}

typedef _Doc = QueryDocumentSnapshot<Map<String, dynamic>>;

class _AdminControlTabState extends State<AdminControlTab> {
  static const _limit = 100;

  final OrgPaths _org = OrgPaths.current;
  late final _organisation = _org.organisation.snapshots();
  late final _requests = _org.batches
      .where('status', isEqualTo: BatchStatus.controle.value)
      .limit(_limit)
      .snapshots();
  late final _exports = _org.batches
      .where('toReview', isEqualTo: true)
      .limit(_limit)
      .snapshots();
  bool _isBusy = false;

  String get _myUid => AuthService.instance.currentUser?.id ?? '';

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _isBusy = true);
    String message;
    try {
      await action();
      message = done;
    } on AdminActionException catch (e) {
      message = e.message;
    } on AccessDeniedException catch (e) {
      message = e.message;
    }
    if (!mounted) return;
    setState(() => _isBusy = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Motif de 3 caractères au moins (exigé par les règles), ou `null`.
  Future<String?> _askNote(String title, String hint) async {
    final note = await askReason(context, title: title, hint: hint);
    if (note == null || !mounted) return null;
    if (note.trim().length >= 3) return note.trim();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Motif obligatoire (3 caracteres au moins).'),
      ),
    );
    return null;
  }

  Future<void> _decide(_Doc doc, String key, {required bool approve}) async {
    String? refusal;
    if (!approve) {
      refusal = await _askNote('Motif du refus', 'Ex : carte deja remise');
      if (refusal == null) return;
    }
    await _run(
      () => AdminActions.decideReprint(
        batchId: doc.id,
        cardKey: key,
        cardLabel: CardIdentifier.labelOfKey(key),
        askedReason: '${(doc.data()['reasons'] as Map)[key]}',
        refusal: refusal,
      ),
      approve ? 'Reimpression approuvee.' : 'Reimpression refusee.',
    );
  }

  Future<void> _review(String batchId) async {
    final note = await _askNote(
      'Sortie verifiee',
      'Ex : planche detruite, carte non remise',
    );
    if (note == null) return;
    await _run(
      () => AdminActions.reviewExport(batchId, note),
      'Verification enregistree.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: _organisation,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text("Impossible de lire l'organisation.");
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final required = snapshot.data!.data()?['reprintApproval'] == true;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  child: SwitchListTile(
                    title: const Text('Approuver chaque reimpression'),
                    subtitle: const Text(
                      "Un admin autre que l'operateur doit donner son accord "
                      'avant le PDF. Les cartes inedites ne sont pas concernees.',
                    ),
                    value: required,
                    onChanged: _isBusy
                        ? null
                        : (value) => _run(
                            () => AdminActions.setReprintApproval(value),
                            value
                                ? 'Approbation activee.'
                                : 'Approbation desactivee.',
                          ),
                  ),
                ),
                if (required) ...[
                  _title('Reimpressions a approuver'),
                  _list(
                    _requests,
                    'Aucune demande en attente.',
                    _buildRequests,
                  ),
                ],
              ],
            );
          },
        ),
        _title('Sorties a verifier'),
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            "PDF sortis de l'application sans impression confirmee, ou avec "
            'une anomalie. Une sortie est notee des la demande, meme si '
            "l'operateur a ensuite ferme la fenetre.",
            style: TextStyle(fontSize: 12),
          ),
        ),
        _list(_exports, 'Rien a verifier.', _buildExport),
      ],
    );
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(
      text,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
    ),
  );

  Widget _list(
    Stream<QuerySnapshot<Map<String, dynamic>>> stream,
    String empty,
    List<Widget> Function(_Doc doc) build,
  ) => StreamBuilder(
    stream: stream,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Text('Chargement impossible.');
      if (!snapshot.hasData) return const LinearProgressIndicator();
      final docs = snapshot.data!.docs;
      final tiles = [for (final doc in docs) ...build(doc)];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tiles.isEmpty) Text(empty),
          ...tiles,
          if (docs.length == _limit)
            const Text('Liste limitee aux 100 premiers lots.'),
        ],
      );
    },
  );

  List<Widget> _buildRequests(_Doc doc) {
    final data = doc.data();
    final own = data['ownerUid'] == _myUid;
    return [
      for (final key in ReprintApproval.of(data).pending)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  CardIdentifier.labelOfKey(key),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                Text('Motif : ${(data['reasons'] as Map)[key]}'),
                Text(
                  'Operateur : ${data['ownerName']} · lot ${doc.id}',
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                if (own)
                  const Text('Votre propre lot : un autre admin doit decider.')
                else
                  // Même poids visuel : ne pas pousser à valider sans lire.
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _isBusy
                              ? null
                              : () => _decide(doc, key, approve: false),
                          child: const Text('Refuser'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _isBusy
                              ? null
                              : () => _decide(doc, key, approve: true),
                          child: const Text('Approuver'),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> _buildExport(_Doc doc) {
    final data = doc.data();
    final status = BatchStatus.tryParse(data['status'] as String?);
    final confirmed = (data['confirmedKeys'] as List? ?? []).toSet();
    final unproven = (data['exportedKeys'] as List? ?? [])
        .where((key) => !confirmed.contains(key))
        .length;
    final mismatches = (data['mismatchCount'] as num?)?.toInt() ?? 0;
    final cancelReason = '${data['cancelReason'] ?? ''}'.trim();
    final exportedAt = data['lastExportedAt'];
    String two(int n) => n.toString().padLeft(2, '0');
    final date = exportedAt is Timestamp ? exportedAt.toDate() : null;
    return [
      Card(
        child: ListTile(
          title: Text('${data['ownerName']} · ${status?.label ?? ''}'),
          subtitle: Text(
            [
              if (date != null)
                'Derniere sortie : ${two(date.day)}/${two(date.month)}/'
                    '${date.year} ${two(date.hour)}:${two(date.minute)} '
                    '(${data['exportCount']} au total)',
              if (unproven > 0)
                '$unproven carte(s) sortie(s) sans confirmation',
              if (mismatches > 0)
                '$mismatches numero(s) saisi(s) different(s) du numero lu',
              if (data['lateReasons'] == true)
                'Motif de reimpression ajoute apres la sortie',
              if (cancelReason.isNotEmpty) "Motif d'annulation : $cancelReason",
              'Lot ${doc.id}',
            ].join('\n'),
          ),
          trailing: status?.isTerminal == true && data['ownerUid'] != _myUid
              ? TextButton(
                  onPressed: _isBusy ? null : () => _review(doc.id),
                  child: const Text('Verifie'),
                )
              : null,
        ),
      ),
    ];
  }
}
