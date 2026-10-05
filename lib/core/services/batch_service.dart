import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import 'auth_service.dart';
import 'batch_state.dart';
import 'role_policy.dart';
import 'student_batch.dart';

/// Erreur métier renvoyée par une opération de lot (message affichable).
class BatchException implements Exception {
  final String message;

  /// Identifiants des cartes en conflit avec l'historique, le cas échéant.
  final List<String> conflicts;

  const BatchException(this.message, {this.conflicts = const []});

  @override
  String toString() => message;
}

/// Appel d'une Cloud Function : nom + données -> réponse.
typedef BatchCaller =
    Future<Map<String, dynamic>> Function(
      String name,
      Map<String, dynamic> data,
    );

/// Lecture de l'état d'un lot sur le serveur (jamais dans le cache local).
typedef BatchStatusReader = Future<String?> Function(String batchId);

/// Résultat d'une confirmation d'impression.
class ConfirmResult {
  final bool ok;
  final int printed;
  final int reprints;
  final List<String> conflicts;

  const ConfirmResult({
    required this.ok,
    this.printed = 0,
    this.reprints = 0,
    this.conflicts = const [],
  });
}

/// Toutes les transitions de lot passent par les Cloud Functions : le client
/// vérifie la transition et le rôle pour l'interface, le serveur fait foi.
/// Hors ligne, l'appel échoue et le lot reste dans son dernier état serveur.
class BatchService {
  static final BatchService instance = BatchService._internal(
    _callFunction,
    _readStatusFromServer,
  );

  /// Pour les tests : service branché sur un appelant (et un lecteur
  /// d'état) simulés.
  BatchService.withCaller(this._call, {BatchStatusReader? statusReader})
    : _readStatus = statusReader ?? ((_) async => null);

  BatchService._internal(this._call, this._readStatus);

  final BatchCaller _call;
  final BatchStatusReader _readStatus;

  static Future<String?> _readStatusFromServer(String batchId) async {
    final snapshot = await FirebaseFirestore.instance
        .collection('batches')
        .doc(batchId)
        .get(const GetOptions(source: Source.server));
    return snapshot.data()?['status'] as String?;
  }

  /// État du lot selon le serveur, ou `null` si injoignable. Sert à se
  /// resynchroniser quand une réponse a été perdue (coupure réseau après
  /// que le serveur a appliqué la transition).
  Future<BatchStatus?> fetchServerStatus(String batchId) async {
    try {
      return BatchStatus.tryParse(await _readStatus(batchId));
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>> _callFunction(
    String name,
    Map<String, dynamic> data,
  ) async {
    final result = await FirebaseFunctions.instance
        .httpsCallable(name)
        .call<Map<String, dynamic>>(data);
    return Map<String, dynamic>.from(result.data);
  }

  Future<Map<String, dynamic>> _invoke(
    String name,
    Map<String, dynamic> data,
  ) async {
    try {
      return await _call(name, data);
    } on FirebaseFunctionsException catch (e) {
      final details = e.details;
      final conflicts = details is Map && details['conflicts'] is List
          ? List<String>.from(details['conflicts'] as List)
          : const <String>[];
      throw BatchException(
        _isOffline(e.code)
            ? 'Connexion requise : le lot reste dans son dernier etat enregistre sur le serveur.'
            : (e.message ?? 'Operation impossible.'),
        conflicts: conflicts,
      );
    } on BatchException {
      rethrow;
    } catch (_) {
      throw const BatchException(
        'Connexion requise : le lot reste dans son dernier etat enregistre sur le serveur.',
      );
    }
  }

  static bool _isOffline(String code) =>
      code == 'unavailable' || code == 'deadline-exceeded';

  void _requireTransition(BatchStatus from, BatchStatus to) {
    AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    if (!BatchStateMachine.canTransition(from, to)) {
      throw BatchException(
        'Transition refusee : ${from.label} -> ${to.label}.',
      );
    }
  }

  static String decisionValue(CardDecision decision) => switch (decision) {
    CardDecision.aucune => 'new',
    CardDecision.retirer => 'removed',
    CardDecision.reimprimer => 'reprint',
    CardDecision.attenteApprobation => 'pending_approval',
  };

  /// brouillon -> contrôlé. Le serveur relit l'historique et refuse si une
  /// carte déjà imprimée n'a pas de décision. Retourne l'identifiant du lot.
  Future<String> submit(StudentBatchDraft draft, {String? batchId}) async {
    _requireTransition(BatchStatus.brouillon, BatchStatus.controle);
    if (!draft.canProceed) {
      throw BatchException(draft.blockingIssues().first);
    }
    final response = await _invoke('submitBatch', {
      'batchId': ?batchId,
      'items': [
        for (final card in draft.cards)
          if (card.identifier != null)
            {
              'idType': card.identifier!.type.value,
              'value': card.identifier!.value,
              'decision': decisionValue(card.decision),
              'reason': card.reason,
            },
      ],
    });
    return response['batchId'] as String;
  }

  /// Transitions hors confirmation (retour en brouillon, PDF préparé,
  /// enregistré, envoyé à l'imprimerie, annulé).
  Future<void> transition(
    String batchId,
    BatchStatus from,
    BatchStatus to, {
    String? pdfSha256,
    String? reason,
  }) async {
    if (to == BatchStatus.impressionConfirmee) {
      throw const BatchException('Utilisez la confirmation d\'impression.');
    }
    _requireTransition(from, to);
    await _invoke('transitionBatch', {
      'batchId': batchId,
      'to': to.value,
      'pdfSha256': ?pdfSha256,
      'reason': ?reason,
    });
  }

  /// Confirmation d'impression atomique : c'est seulement ici que les cartes
  /// sont marquées imprimées. En cas de conflit (carte imprimée entre-temps
  /// par un autre lot), le lot revient en brouillon.
  Future<ConfirmResult> confirm(String batchId, BatchStatus from) async {
    _requireTransition(from, BatchStatus.impressionConfirmee);
    final response = await _invoke('confirmBatch', {'batchId': batchId});
    return ConfirmResult(
      ok: response['ok'] == true,
      printed: (response['printed'] as num?)?.toInt() ?? 0,
      reprints: (response['reprints'] as num?)?.toInt() ?? 0,
      conflicts: List<String>.from(response['conflicts'] as List? ?? const []),
    );
  }

  /// Rapport (« Envoyer le rapport ») : envoyé par le serveur aux
  /// destinataires autorisés. Idempotent : un nouvel appel ne renvoie qu'aux
  /// destinataires en échec. Retourne un message affichable.
  Future<String> sendReport(String batchId, {String kind = 'final'}) async {
    if (kind == 'audit') {
      AuthService.instance.requirePermission(AppAction.administration);
    } else {
      AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
    }
    final response = await _invoke('sendReport', {
      'batchId': batchId,
      'kind': kind,
    });
    return switch (response['status']) {
      'sent' => 'Rapport envoye.',
      'already_sent' => 'Rapport deja envoye : aucun doublon.',
      'in_progress' => 'Envoi deja en cours.',
      _ =>
        "Echec de l'envoi du rapport : il est journalise et visible des "
            'administrateurs.',
    };
  }

  /// « Classer carte de visite » : trace la duplication sur le serveur avant
  /// de générer le PDF. Hors ligne : refus.
  Future<void> recordDuplication(int copies) async {
    AuthService.instance.requirePermission(AppAction.classerCarteVisite);
    await _invoke('recordDuplication', {'copies': copies});
  }
}
