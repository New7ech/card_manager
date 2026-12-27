import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'conflict_reasons_dialog.dart';
import 'reason_dialog.dart';

import '../core/services/auth_service.dart';
import '../core/services/batch_service.dart';
import '../core/services/batch_state.dart';
import '../core/services/card_identifier.dart';
import '../core/services/database_service.dart';
import '../core/services/org_paths.dart';
import '../core/services/private_pdfs.dart';
import '../core/services/role_policy.dart';

/// Lots de l'opérateur non terminés : permet de confirmer plus tard
/// l'impression d'un lot enregistré ou envoyé à l'imprimerie, ou d'annuler.
class MyBatchesScreen extends StatefulWidget {
  const MyBatchesScreen({super.key});

  @override
  State<MyBatchesScreen> createState() => _MyBatchesScreenState();
}

class _MyBatchesScreenState extends State<MyBatchesScreen> {
  final OrgPaths _org = OrgPaths.current;
  bool _isBusy = false;
  int _limit = ReadLimits.page;
  late var _stream = _load();

  /// Lots non terminés seulement, les plus récents d'abord.
  Stream<QuerySnapshot<Map<String, dynamic>>> _load() => _org.batches
      .where('ownerUid', isEqualTo: AuthService.instance.currentUser?.id ?? '')
      .where(
        'status',
        whereIn: [
          for (final s in BatchStatus.values)
            if (!s.isTerminal) s.value,
        ],
      )
      .orderBy('updatedAt', descending: true)
      .limit(_limit)
      .snapshots();

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    // Le dernier message remplace le précédent (pas de file d'attente).
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Colors.red.shade800 : null,
        ),
      );
  }

  Future<void> _run(Future<void> Function() step) async {
    setState(() => _isBusy = true);
    try {
      await step();
    } on BatchException catch (e) {
      _showSnackBar(e.message, isError: true);
    } on AccessDeniedException catch (e) {
      _showSnackBar(e.message, isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<bool> _ask(String title, String message) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Retour'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirmer'),
          ),
        ],
      ),
    );
    return answer == true;
  }

  Future<void> _confirm(String batchId, BatchStatus status, int count) async {
    // Reprise d'une confirmation par paquets : pas de nouvelle question.
    final sure =
        status == BatchStatus.confirmationEnCours ||
        await _ask(
          "Confirmer l'impression",
          'Confirmez-vous que les $count carte(s) du lot ont bien ete '
              'imprimees ? Cette action est definitive.',
        );
    if (!sure) return;
    ConfirmResult? partial;
    await _run(() async {
      final result = await BatchService.instance.confirm(batchId, status);
      if (!result.ok) {
        if (result.status == BatchStatus.brouillon) {
          _showSnackBar(
            'Carte(s) imprimee(s) entre-temps : '
            '${result.conflicts.map(CardIdentifier.labelOfKey).join(', ')}. '
            "Le lot est revenu en brouillon : reprenez-le depuis « Classer "
            "carte d'etudiant ».",
            isError: true,
          );
        } else {
          partial = result;
        }
        return;
      }
      await DatabaseService.instance.logActivity(
        AuthService.instance.currentUser?.username ?? 'Inconnu',
        'Classement',
        'Lot $batchId confirme : ${result.printed} carte(s), '
            '${result.reprints} reimpression(s).',
        count: result.printed,
      );
      await PrivatePdfs.instance.deleteForBatch(batchId);
      _showSnackBar('Impression confirmee : ${result.printed} carte(s).');
    });

    // Confirmation partielle : motif exigé pour les cartes en conflit.
    final pending = partial;
    if (pending == null || !mounted) return;
    final reasons = await askConflictReasons(context, pending.conflicts);
    if (reasons == null || !mounted) return;
    var saved = false;
    await _run(() async {
      await BatchService.instance.resolveConflicts(batchId, reasons);
      saved = true;
    });
    if (saved) {
      await _confirm(batchId, BatchStatus.confirmationEnCours, count);
    }
  }

  Future<void> _cancel(String batchId, BatchStatus status) async {
    final reason = await askReason(
      context,
      title: 'Annuler le lot',
      hint: 'Motif (obligatoire si le PDF est sorti)',
      cancelLabel: 'Retour',
      confirmLabel: 'Annuler le lot',
    );
    if (reason == null) return;
    await _run(() async {
      await BatchService.instance.transition(
        batchId,
        status,
        BatchStatus.annule,
        reason: reason,
      );
      await PrivatePdfs.instance.deleteForBatch(batchId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mes lots en cours')),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _stream,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text('Impossible de charger les lots.'));
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final docs = snapshot.data!.docs;
          if (docs.isEmpty) {
            return const Center(child: Text('Aucun lot en cours.'));
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (final doc in docs) _buildTile(doc),
              if (docs.length == _limit)
                TextButton(
                  onPressed: () => setState(() {
                    _limit += ReadLimits.page;
                    _stream = _load();
                  }),
                  child: const Text('Voir plus'),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTile(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    final status = BatchStatus.tryParse(data['status'] as String?)!;
    final count = (data['cardCount'] as num?)?.toInt() ?? 0;
    final reprints = (data['reprintCount'] as num?)?.toInt() ?? 0;
    final canConfirm = BatchStateMachine.canTransition(
      status,
      BatchStatus.impressionConfirmee,
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Lot ${doc.id}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              '${status.label} · $count carte(s) · $reprints reimpression(s)',
            ),
            if (status == BatchStatus.controle ||
                status == BatchStatus.brouillon)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Le PDF doit etre prepare depuis l\'ecran du lot ; '
                  'vous pouvez seulement annuler ce lot ici.',
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                ),
              ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (BatchStateMachine.canTransition(status, BatchStatus.annule))
                  TextButton(
                    onPressed: _isBusy ? null : () => _cancel(doc.id, status),
                    child: const Text('Annuler'),
                  ),
                if (canConfirm)
                  ElevatedButton(
                    onPressed: _isBusy
                        ? null
                        : () => _confirm(doc.id, status, count),
                    child: Text(
                      status == BatchStatus.confirmationEnCours
                          ? 'Reprendre la confirmation'
                          : "Confirmer l'impression",
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
