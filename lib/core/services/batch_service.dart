import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'auth_service.dart';
import 'batch_backend.dart';
import 'batch_state.dart';
import 'role_policy.dart';
import 'student_batch.dart';
import 'student_draft_store.dart';

export 'batch_backend.dart' show BatchException, ReprintApproval;

/// Résultat d'une confirmation d'impression.
class ConfirmResult {
  /// Toutes les cartes du lot sont confirmées.
  final bool ok;
  final int printed;
  final int reprints;

  /// Clés des cartes imprimées entre-temps par un autre lot, sans motif
  /// (libellé : CardIdentifier.labelOfKey).
  final List<String> conflicts;

  /// État du lot après l'opération.
  final BatchStatus status;

  const ConfirmResult({
    required this.ok,
    required this.status,
    this.printed = 0,
    this.reprints = 0,
    this.conflicts = const [],
  });
}

/// Toutes les opérations de lot. Le client vérifie la transition et le rôle
/// pour l'interface ; les règles Firestore font foi. Hors ligne, chaque
/// opération échoue et le lot reste dans son dernier état serveur.
class BatchService {
  static final BatchService instance = BatchService(FirestoreBatchBackend());

  /// [backend] injectable pour les tests.
  BatchService(this._backend);

  final BatchBackend _backend;

  static const _offlineMessage =
      'Connexion requise : le lot reste dans son dernier etat enregistre sur le serveur.';

  Future<T> _guard<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on BatchException {
      rethrow;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw const BatchException(
          'Operation refusee par les regles de securite '
          '(role, etat du lot ou historique modifie).',
        );
      }
      throw const BatchException(_offlineMessage);
    } on TimeoutException {
      throw const BatchException(_offlineMessage);
    } catch (_) {
      throw const BatchException(_offlineMessage);
    }
  }

  void _requireTransition(BatchStatus from, BatchStatus to) {
    AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    if (!BatchStateMachine.canTransition(from, to)) {
      throw BatchException(
        'Transition refusee : ${from.label} -> ${to.label}.',
      );
    }
  }

  ({String uid, String username}) _me() {
    final user = AuthService.instance.currentUser!;
    return (uid: user.id, username: user.username);
  }

  static String decisionValue(CardDecision decision) => switch (decision) {
    CardDecision.aucune => 'new',
    CardDecision.retirer => 'removed',
    CardDecision.reimprimer => 'reprint',
  };

  /// Contenu du lot enregistré à la validation (identique aux attentes de
  /// validBatchContent dans firestore.rules).
  static Map<String, dynamic> batchContent(StudentBatchDraft draft) {
    final identified = draft.cards.where((c) => c.identifier != null).toList();
    final toPrint = identified.where((c) => !c.isRemoved).toList();
    final reasons = {
      for (final c in toPrint)
        if (c.decision == CardDecision.reimprimer) c.identifier!.key: c.reason,
    };
    return {
      'items': [
        for (final c in identified)
          {
            'key': c.identifier!.key,
            'idType': c.identifier!.type.value,
            'value': c.identifier!.value,
            'decision': decisionValue(c.decision),
            'reason': c.reason,
            'printCountAtCheck': c.history?.printCount ?? 0,
            // Numéro lu sur la carte et remplacé par une saisie différente.
            'readValue': ?c.replacedReading,
          },
      ],
      'itemKeys': [for (final c in toPrint) c.identifier!.key],
      'reasons': reasons,
      'cardCount': toPrint.length,
      'reprintCount': reasons.length,
      'removedCount': identified.length - toPrint.length,
      'mismatchCount': toPrint.where((c) => c.replacedReading != null).length,
    };
  }

  /// État du lot selon le serveur, ou `null` si injoignable (sert à se
  /// resynchroniser après une réponse perdue).
  Future<BatchStatus?> fetchServerStatus(String batchId) async {
    try {
      return BatchStatus.tryParse(await _backend.readStatus(batchId));
    } catch (_) {
      return null;
    }
  }

  /// brouillon -> contrôlé. Retourne l'identifiant du lot (proposé par
  /// l'app : une nouvelle tentative retrouve le même lot).
  Future<String> submit(StudentBatchDraft draft, {String? batchId}) async {
    _requireTransition(BatchStatus.brouillon, BatchStatus.controle);
    if (!draft.canProceed) {
      throw BatchException(draft.blockingIssues().first);
    }
    final id = batchId ?? newBatchId();
    final me = _me();
    await _guard(
      () => _backend.submit(
        batchId: id,
        ownerUid: me.uid,
        ownerName: me.username,
        content: batchContent(draft),
        fingerprints: [for (final c in draft.cards) ?c.fingerprint?.value],
      ),
    );
    return id;
  }

  /// Réimpressions encore à approuver, ou refusées, avant le PDF.
  Future<ReprintApproval> fetchApproval(String batchId) =>
      _guard(() => _backend.readApproval(batchId));

  /// Trace la sortie du PDF, datée et attribuée. Hors ligne : refus, le
  /// fichier ne doit pas quitter l'application.
  Future<void> recordExport(String batchId, {required String channel}) async {
    AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    final me = _me();
    await _guard(
      () => _backend.recordExport(
        batchId,
        channel: channel,
        uid: me.uid,
        username: me.username,
      ),
    );
  }

  /// Transitions hors confirmation.
  Future<void> transition(
    String batchId,
    BatchStatus from,
    BatchStatus to, {
    String? pdfSha256,
    String? reason,
  }) async {
    if (to == BatchStatus.impressionConfirmee ||
        to == BatchStatus.confirmationEnCours) {
      throw const BatchException("Utilisez la confirmation d'impression.");
    }
    if (to == BatchStatus.annule) {
      // Le propriétaire ou un admin peut annuler.
      if (!RolePolicy.can(
        AuthService.instance.currentUser?.role,
        AppAction.administration,
      )) {
        AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
      }
      if (!BatchStateMachine.canTransition(from, to)) {
        throw BatchException(
          'Transition refusee : ${from.label} -> ${to.label}.',
        );
      }
    } else {
      _requireTransition(from, to);
    }
    await _guard(
      () => _backend.setStatus(
        batchId,
        from: from,
        to: to,
        extra: {
          'pdfSha256': ?pdfSha256,
          if (to == BatchStatus.annule) 'cancelReason': (reason ?? '').trim(),
        },
      ),
    );
  }

  /// Confirmation d'impression, par paquets. C'est seulement ici que les
  /// cartes sont marquées imprimées. Si une carte a été imprimée entre-temps
  /// par un autre lot :
  /// - avant toute confirmation, le lot revient en brouillon (à revérifier) ;
  /// - en cours de confirmation, un motif est demandé pour cette carte
  ///   ([resolveConflicts]) puis la confirmation reprend.
  Future<ConfirmResult> confirm(String batchId, BatchStatus from) async {
    if (!RolePolicy.can(
      AuthService.instance.currentUser?.role,
      AppAction.administration,
    )) {
      AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    }
    if (!BatchStateMachine.canConfirm(from)) {
      throw BatchException('Confirmation impossible depuis « ${from.label} ».');
    }
    final me = _me();
    var printed = 0;
    var reprints = 0;
    while (true) {
      final outcome = await _guard(
        () => _backend.confirmChunk(batchId, actorUid: me.uid),
      );
      if (outcome.conflicts.isNotEmpty) {
        if (outcome.confirmedBefore == 0) {
          await _guard(
            () => _backend.setStatus(
              batchId,
              from: outcome.statusBefore,
              to: BatchStatus.brouillon,
            ),
          );
          return ConfirmResult(
            ok: false,
            status: BatchStatus.brouillon,
            conflicts: outcome.conflicts,
            printed: printed,
            reprints: reprints,
          );
        }
        return ConfirmResult(
          ok: false,
          status: BatchStatus.confirmationEnCours,
          conflicts: outcome.conflicts,
          printed: printed,
          reprints: reprints,
        );
      }
      printed += outcome.printed;
      reprints += outcome.reprints;
      if (outcome.complete) {
        // Flux d'activité : non bloquant (mis en file s'il le faut).
        unawaited(
          _backend
              .logImpression(
                batchId: batchId,
                count: outcome.cardCount,
                uid: me.uid,
                username: me.username,
              )
              .catchError((_) {}),
        );
        return ConfirmResult(
          ok: true,
          status: BatchStatus.impressionConfirmee,
          printed: printed,
          reprints: reprints,
        );
      }
    }
  }

  /// Motifs pour les cartes imprimées entre-temps (clé de carte -> motif).
  /// Un motif ne peut qu'être ajouté, jamais modifié (règles Firestore).
  Future<void> resolveConflicts(
    String batchId,
    Map<String, String> reasonsByKey,
  ) async {
    AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    if (reasonsByKey.values.any((r) => r.trim().isEmpty)) {
      throw const BatchException('Le motif de reimpression est obligatoire.');
    }
    await _guard(() => _backend.addReasons(batchId, reasonsByKey));
  }

  /// « Envoyer le rapport » : publie le rapport final aux administrateurs,
  /// une seule fois (identifiant fixe). Retourne un message affichable.
  Future<String> sendReport(String batchId) async {
    AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    final created = await _guard(
      () => _backend.publishFinalReport(batchId, actorUid: _me().uid),
    );
    return created ? 'Rapport envoye.' : 'Rapport deja envoye.';
  }

  /// « Classer carte de visite » : trace la duplication (empreinte et motif)
  /// avant de générer le PDF. Refusée hors ligne, si un identifiant
  /// d'étudiant est lu sur la carte ([studentCardRead], Android seulement) ou
  /// si l'image est déjà passée dans un lot de cartes d'étudiant.
  Future<void> recordDuplication({
    required int copies,
    required String fingerprint,
    required String reason,
    bool studentCardRead = false,
  }) async {
    AuthService.instance.requirePermission(AppAction.classerCarteVisite);
    if (copies < 1 || copies > 30) {
      throw const BatchException('Nombre de copies invalide (1 a 30).');
    }
    if (reason.trim().length < 3) {
      throw const BatchException('Motif obligatoire (3 caracteres au moins).');
    }
    if (studentCardRead ||
        await _guard(() => _backend.isStudentImage(fingerprint))) {
      throw const BatchException(
        "C'est une carte d'etudiant : utilisez « Classer carte d'etudiant », "
        'qui verifie les reimpressions.',
      );
    }
    final me = _me();
    await _guard(
      () => _backend.recordDuplication(
        copies: copies,
        fingerprint: fingerprint,
        reason: reason.trim(),
        uid: me.uid,
        username: me.username,
      ),
    );
  }
}
