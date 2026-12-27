import 'package:card_manager/core/services/batch_backend.dart';
import 'package:card_manager/core/services/batch_state.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

/// Stockage de lots en mémoire pour les tests : même logique métier que
/// FirestoreBatchBackend (paquets, conflits, rapport d'audit), avec
/// simulation du réseau.
class MemoryBatchBackend implements BatchBackend {
  /// Hors ligne : toute opération échoue sans rien appliquer.
  bool offline = false;

  /// Réponse perdue : l'opération est appliquée, puis l'appel échoue.
  bool loseResponse = false;

  final Map<String, Map<String, dynamic>> batches = {};

  /// Historique : clé de carte -> nombre d'impressions.
  final Map<String, int> cards = {};
  final Set<String> reports = {};
  final List<int> duplications = [];
  final Set<String> studentImages = {};
  final List<({String batchId, String channel})> exports = [];

  /// Option de l'organisation : réimpressions à approuver.
  bool approvalRequired = false;
  final List<String> calls = [];

  void _network() {
    if (offline) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
  }

  void _response() {
    if (loseResponse) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
  }

  @override
  Future<void> submit({
    required String batchId,
    required String ownerUid,
    required String ownerName,
    required Map<String, dynamic> content,
    List<String> fingerprints = const [],
  }) async {
    _network();
    calls.add('submit');
    final existing = batches[batchId];
    if (existing != null && existing['status'] != 'brouillon') {
      throw const BatchException('Le lot est deja controle.');
    }
    batches[batchId] = {
      ...?existing,
      ...content,
      'ownerUid': ownerUid,
      'ownerName': ownerName,
      'status': 'controle',
      'confirmedKeys': existing?['confirmedKeys'] ?? <String>[],
    };
    studentImages.addAll(fingerprints);
    _response();
  }

  @override
  Future<void> recordExport(
    String batchId, {
    required String channel,
    required String uid,
    required String username,
  }) async {
    _network();
    calls.add('recordExport:$channel');
    exports.add((batchId: batchId, channel: channel));
    final b = batches[batchId]!;
    b['exportCount'] = (b['exportCount'] as int? ?? 0) + 1;
    _response();
  }

  @override
  Future<ReprintApproval> readApproval(String batchId) async {
    _network();
    return approvalRequired
        ? ReprintApproval.of(batches[batchId]!)
        : const ReprintApproval();
  }

  @override
  Future<bool> isStudentImage(String fingerprint) async {
    _network();
    return studentImages.contains(fingerprint);
  }

  @override
  Future<void> setStatus(
    String batchId, {
    required BatchStatus from,
    required BatchStatus to,
    Map<String, dynamic> extra = const {},
  }) async {
    _network();
    calls.add('setStatus:${to.value}');
    final batch = batches[batchId];
    if (batch?['status'] != from.value) {
      throw const BatchException("Le lot a change d'etat sur le serveur.");
    }
    if (to == BatchStatus.annule &&
        (batch!['exportCount'] as int? ?? 0) > 0 &&
        '${extra['cancelReason'] ?? ''}'.trim().length < 3) {
      throw const BatchException(cancelReasonRequired);
    }
    batch!
      ..addAll(extra)
      ..['status'] = to.value;
    _response();
  }

  @override
  Future<ChunkOutcome> confirmChunk(
    String batchId, {
    required String actorUid,
    int maxCards = FirestoreBatchBackend.maxCardsPerChunk,
  }) async {
    _network();
    calls.add('confirmChunk');
    final b = batches[batchId]!;
    final statusBefore = BatchStatus.tryParse(b['status'] as String)!;
    if (!BatchStateMachine.canConfirm(statusBefore)) {
      throw const BatchException('Confirmation impossible.');
    }
    final itemKeys = List<String>.from(b['itemKeys'] as List);
    final confirmed = List<String>.from(b['confirmedKeys'] as List);
    final reasons = Map<String, dynamic>.from(b['reasons'] as Map);
    final pending = itemKeys
        .where((k) => !confirmed.contains(k))
        .take(maxCards)
        .toList();

    final conflicts = [
      for (final k in pending)
        if ((cards[k] ?? 0) > 0 && (reasons[k] as String? ?? '').isEmpty) k,
    ];
    if (conflicts.isNotEmpty) {
      return ChunkOutcome(
        complete: false,
        printed: 0,
        reprints: 0,
        conflicts: conflicts,
        confirmedBefore: confirmed.length,
        statusBefore: statusBefore,
        cardCount: itemKeys.length,
      );
    }
    var reprints = 0;
    for (final k in pending) {
      if ((cards[k] ?? 0) > 0) reprints++;
      cards[k] = (cards[k] ?? 0) + 1;
    }
    final all = [...confirmed, ...pending];
    final complete = all.length == itemKeys.length;
    b
      ..['confirmedKeys'] = all
      ..['status'] = complete
          ? BatchStatus.impressionConfirmee.value
          : BatchStatus.confirmationEnCours.value;
    if (complete) reports.add('${batchId}_audit');
    final outcome = ChunkOutcome(
      complete: complete,
      printed: pending.length,
      reprints: reprints,
      conflicts: const [],
      confirmedBefore: confirmed.length,
      statusBefore: statusBefore,
      cardCount: itemKeys.length,
    );
    _response();
    return outcome;
  }

  @override
  Future<void> addReasons(String batchId, Map<String, String> reasons) async {
    _network();
    calls.add('addReasons');
    final existing = batches[batchId]!['reasons'] as Map;
    for (final e in reasons.entries) {
      existing.putIfAbsent(e.key, () => e.value);
    }
  }

  @override
  Future<String?> readStatus(String batchId) async {
    _network();
    return batches[batchId]?['status'] as String?;
  }

  @override
  Future<bool> publishFinalReport(
    String batchId, {
    required String actorUid,
  }) async {
    _network();
    calls.add('publishFinalReport');
    return reports.add('${batchId}_final');
  }

  @override
  Future<void> recordDuplication({
    required int copies,
    required String fingerprint,
    required String reason,
    required String uid,
    required String username,
  }) async {
    _network();
    calls.add('recordDuplication');
    duplications.add(copies);
  }

  @override
  Future<void> logImpression({
    required String batchId,
    required int count,
    required String uid,
    required String username,
  }) async {
    calls.add('logImpression:$count');
  }
}
