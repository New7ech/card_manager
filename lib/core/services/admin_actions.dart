import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

import 'auth_service.dart';
import 'org_paths.dart';
import 'retention.dart';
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
    required Timestamp expireAt,
    String? refId,
  }) {
    final log = OrgPaths.current.activityFeed.doc();
    tx.update(target, {
      ...data,
      'updatedAt': FieldValue.serverTimestamp(),
      'adminLogId': log.id,
    });
    tx.set(log, _entry(action, details, refId ?? target.id, expireAt));
  }

  static Map<String, dynamic> _entry(
    String action,
    String details,
    String refId,
    Timestamp expireAt,
  ) {
    final me = AuthService.instance.currentUser!;
    return {
      'userId': me.id,
      'username': me.username,
      'action': action,
      'details': details.length > 500 ? details.substring(0, 500) : details,
      'count': null,
      'timestamp': FieldValue.serverTimestamp(),
      'refId': refId,
      'expireAt': expireAt,
    };
  }

  /// Date de fin d'une trace, à lire avant toute écriture de [tx].
  static Future<Timestamp> journalEnd(Transaction tx) async =>
      (await RetentionPeriods.read(tx, OrgPaths.current)).journalEnd;

  static Future<void> _run(
    Future<void> Function(Transaction tx, Timestamp end) body, {
    AppAction? permission = AppAction.administration,
  }) async {
    if (permission != null) AuthService.instance.requirePermission(permission);
    // Sur le web, Firestore ne rend pas l'exception Dart telle quelle.
    AdminActionException? refused;
    try {
      await FirebaseFirestore.instance.runTransaction((tx) async {
        refused = null;
        try {
          await body(tx, await journalEnd(tx));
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
      (tx, end) async => write(
        tx,
        target: OrgPaths.current.members.doc(uid),
        data: {
          'status': status,
          // Compte supprimé : email effacé, fiche à durée limitée.
          if (status == 'deleted') 'email': FieldValue.delete(),
          'expireAt': status == 'deleted' ? end : FieldValue.delete(),
        },
        expireAt: end,
        action: action,
        details: "$action de l'utilisateur : $name",
      ),
    );
  }

  static Future<void> resetStats(String uid, String name) => _run(
    (tx, end) async => write(
      tx,
      expireAt: end,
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
    (tx, end) async => write(
      tx,
      expireAt: end,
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
  }) => _run((tx, end) async {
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
      expireAt: end,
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
    (tx, end) async => write(
      tx,
      expireAt: end,
      target: OrgPaths.current.batches.doc(batchId),
      data: {'toReview': false, 'reviewNote': note.trim()},
      action: 'Verification Sortie',
      details: 'Lot $batchId verifie : ${note.trim()}',
    ),
  );

  /// Durées de conservation des documents créés à partir de maintenant.
  static Future<void> setRetention(RetentionPeriods periods) => _run(
    (tx, end) async => write(
      tx,
      expireAt: end,
      target: OrgPaths.current.organisation,
      data: {'journalDays': periods.journalDays, 'cardDays': periods.cardDays},
      action: 'Duree Conservation',
      details:
          'Journaux : ${periods.journalDays} jours ; historique des cartes : '
          '${periods.cardDays} jours',
    ),
  );

  /// Trace d'un export complet, écrite avant la lecture des données.
  static Future<void> logExport() => _run(
    (tx, end) async => tx.set(
      OrgPaths.current.activityFeed.doc(),
      _entry(
        'Export Donnees',
        "Export complet des donnees de l'organisation",
        OrgPaths.current.orgId,
        end,
      ),
    ),
  );

  /// Efface l'historique d'une carte à la demande de la personne. La trace ne
  /// garde que l'empreinte de la clé, jamais le numéro.
  static Future<void> eraseCard(String cardKey, String reason) => _run((
    tx,
    end,
  ) async {
    final ref = OrgPaths.current.cards.doc(cardKey);
    final card = (await tx.get(ref)).data();
    if (card == null) {
      throw const AdminActionException('Aucun historique pour cette carte.');
    }
    if (card['lastPrintedByUid'] == AuthService.instance.currentUser!.id) {
      throw const AdminActionException(
        'Vous avez imprime cette carte : un autre admin doit effacer son '
        'historique.',
      );
    }
    final hash = sha256.convert(utf8.encode(cardKey)).toString();
    final lastBatch = card['lastBatchId'] ?? 'inconnu';
    tx.set(
      OrgPaths.current.activityFeed.doc('effacement_${lastBatch}_$hash'),
      _entry('Effacement Carte', reason.trim(), hash, end),
    );
    tx.delete(ref);
  });

  /// Ferme son propre compte. Un admin doit d'abord changer de rôle : il
  /// reste toujours un administrateur.
  static Future<void> leaveOrganisation() {
    final me = AuthService.instance.currentUser;
    if (me == null) throw const AdminActionException('Aucune session active.');
    return _run(
      permission: null,
      (tx, end) async => write(
        tx,
        expireAt: end,
        target: OrgPaths.current.members.doc(me.id),
        data: {
          'status': 'deleted',
          'email': FieldValue.delete(),
          'expireAt': end,
        },
        action: 'Depart',
        details: 'Compte supprime par son titulaire',
      ),
    );
  }
}
