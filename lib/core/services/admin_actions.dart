import 'package:cloud_firestore/cloud_firestore.dart';

import 'auth_service.dart';
import 'org_paths.dart';
import 'role_policy.dart';

class AdminActionException implements Exception {
  final String message;

  const AdminActionException(this.message);

  @override
  String toString() => message;
}

/// Actions d'administration. Chacune est écrite dans la MÊME transaction que
/// sa trace (`activity_feed`) : si la trace ne peut pas être écrite, l'action
/// échoue. Les règles Firestore l'imposent (`adminLogOk`).
class AdminActions {
  AdminActions._();

  static const _statusActions = {
    'active': 'Deblocage',
    'blocked': 'Blocage',
    'deleted': 'Suppression',
  };

  /// Ajoute à [tx] la modification de [target] et sa trace.
  static void write(
    Transaction tx, {
    required JsonDocument target,
    required Map<String, dynamic> data,
    required String action,
    required String details,
    String? refId,
  }) {
    final me = AuthService.instance.currentUser!;
    final log = OrgPaths.current.activityFeed.doc();
    tx.update(target, {
      ...data,
      'updatedAt': FieldValue.serverTimestamp(),
      'adminLogId': log.id,
    });
    tx.set(log, {
      'userId': me.id,
      'username': me.username,
      'action': action,
      'details': details.length > 500 ? details.substring(0, 500) : details,
      'count': null,
      'timestamp': FieldValue.serverTimestamp(),
      'refId': refId ?? target.id,
    });
  }

  static Future<void> _run(Future<void> Function(Transaction tx) body) async {
    AuthService.instance.requirePermission(AppAction.administration);
    // Sur le web, Firestore ne rend pas l'exception Dart telle quelle.
    AdminActionException? refused;
    try {
      await FirebaseFirestore.instance.runTransaction((tx) async {
        refused = null;
        try {
          await body(tx);
        } on AdminActionException catch (e) {
          refused = e;
          rethrow;
        }
      }, timeout: const Duration(seconds: 20));
    } catch (e) {
      final reason = refused;
      if (reason != null) throw reason;
      if (e is FirebaseException && e.code == 'permission-denied') {
        throw const AdminActionException(
          'Action refusee par les regles de securite.',
        );
      }
      throw const AdminActionException(
        "Connexion requise : l'action n'a pas ete faite.",
      );
    }
  }

  static Future<void> setMemberStatus(String uid, String name, String status) {
    final action = _statusActions[status]!;
    return _run(
      (tx) async => write(
        tx,
        target: OrgPaths.current.members.doc(uid),
        data: {'status': status},
        action: action,
        details: "$action de l'utilisateur : $name",
      ),
    );
  }

  static Future<void> resetStats(String uid, String name) => _run(
    (tx) async => write(
      tx,
      target: OrgPaths.current.members.doc(uid),
      data: {
        'stats.classement': 0,
        'stats.duplication': 0,
        'stats.ocr': 0,
        'stats.impressionsConfirmees': 0,
        'stats.reimpressions': 0,
      },
      action: 'Reinitialisation Stats',
      details: 'Compteurs remis a zero pour $name',
    ),
  );

  /// Active ou retire l'approbation obligatoire des réimpressions.
  static Future<void> setReprintApproval(bool required) => _run(
    (tx) async => write(
      tx,
      target: OrgPaths.current.organisation,
      data: {'reprintApproval': required},
      action: 'Option Approbation',
      details: required
          ? 'Approbation des reimpressions activee'
          : 'Approbation des reimpressions desactivee',
    ),
  );

  /// Approuve ([refusal] null) ou refuse UNE réimpression. [askedReason] est
  /// le motif lu par l'admin : s'il a changé entre-temps, rien n'est écrit.
  static Future<void> decideReprint({
    required String batchId,
    required String cardKey,
    required String cardLabel,
    required String askedReason,
    String? refusal,
  }) => _run((tx) async {
    final ref = OrgPaths.current.batches.doc(batchId);
    final batch = (await tx.get(ref)).data();
    final reasons = Map<String, dynamic>.from(batch?['reasons'] as Map? ?? {});
    if (batch?['status'] != 'controle' || reasons[cardKey] != askedReason) {
      throw const AdminActionException(
        'La demande a change ou a ete retiree : relisez la liste.',
      );
    }
    final approvals = Map<String, dynamic>.from(batch!['approvals'] as Map)
      ..remove(cardKey);
    final refusals = Map<String, dynamic>.from(batch['refusals'] as Map)
      ..remove(cardKey);
    if (refusal == null) {
      approvals[cardKey] = askedReason;
    } else {
      refusals[cardKey] = {'reason': askedReason, 'note': refusal.trim()};
    }
    write(
      tx,
      target: ref,
      data: {
        'approvals': approvals,
        'refusals': refusals,
        'lastDecisionKey': cardKey,
      },
      action: refusal == null
          ? 'Approbation Reimpression'
          : 'Refus Reimpression',
      details:
          '$cardLabel (lot $batchId) - motif : $askedReason'
          '${refusal == null ? '' : ' - refus : ${refusal.trim()}'}',
    );
  });

  /// Classe une sortie signalée (lot terminé) avec une note.
  static Future<void> reviewExport(String batchId, String note) => _run(
    (tx) async => write(
      tx,
      target: OrgPaths.current.batches.doc(batchId),
      data: {'toReview': false, 'reviewNote': note.trim()},
      action: 'Verification Sortie',
      details: 'Lot $batchId verifie : ${note.trim()}',
    ),
  );
}
