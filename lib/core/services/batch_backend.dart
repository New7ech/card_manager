import 'package:cloud_firestore/cloud_firestore.dart';

import 'batch_state.dart';
import 'offer.dart';
import 'org_paths.dart';
import 'retention.dart';

const cancelReasonRequired =
    'Le PDF est deja sorti de l\'application : indiquez un motif '
    "d'annulation (3 caracteres au moins).";

/// Erreur métier d'une opération de lot (message affichable).
class BatchException implements Exception {
  final String message;

  /// Clés (`cards/{key}`) des cartes en conflit avec l'historique.
  final List<String> conflicts;

  const BatchException(this.message, {this.conflicts = const []});

  @override
  String toString() => message;
}

/// Résultat d'un paquet de confirmation.
class ChunkOutcome {
  /// Toutes les cartes du lot sont confirmées.
  final bool complete;
  final int printed;
  final int reprints;

  /// Clés des cartes imprimées entre-temps par un autre lot, sans motif dans
  /// ce lot : rien n'a été écrit pour ce paquet.
  final List<String> conflicts;

  /// Nombre de cartes déjà confirmées avant ce paquet.
  final int confirmedBefore;

  /// État du lot lu dans la transaction, avant ce paquet.
  final BatchStatus statusBefore;

  /// Nombre total de cartes à imprimer dans le lot.
  final int cardCount;

  const ChunkOutcome({
    required this.complete,
    required this.printed,
    required this.reprints,
    required this.conflicts,
    required this.confirmedBefore,
    required this.statusBefore,
    required this.cardCount,
  });
}

/// Réimpressions d'un lot qui empêchent de préparer le PDF (vide si
/// l'organisation n'exige pas d'approbation).
class ReprintApproval {
  /// Clés des cartes sans décision d'un admin.
  final List<String> pending;

  /// Clés des cartes refusées -> motif du refus.
  final Map<String, String> refused;

  const ReprintApproval({this.pending = const [], this.refused = const {}});

  bool get isBlocked => pending.isNotEmpty || refused.isNotEmpty;

  /// Une décision ne vaut que pour le motif demandé au moment où elle est
  /// prise (miroir de reprintsApproved dans firestore.rules).
  factory ReprintApproval.of(Map<String, dynamic> batch) {
    final reasons = batch['reasons'] as Map? ?? {};
    final approvals = batch['approvals'] as Map? ?? {};
    final refusals = batch['refusals'] as Map? ?? {};
    final pending = <String>[];
    final refused = <String, String>{};
    for (final entry in reasons.entries) {
      final key = entry.key as String;
      if (approvals[key] == entry.value) continue;
      final refusal = refusals[key];
      if (refusal is Map && refusal['reason'] == entry.value) {
        refused[key] = '${refusal['note']}';
      } else {
        pending.add(key);
      }
    }
    return ReprintApproval(pending: pending, refused: refused);
  }
}

/// Stockage des lots. Formule gratuite (Spark) : pas de serveur applicatif,
/// toutes les opérations sont des transactions Firestore validées par
/// firestore.rules. Les transactions échouent hors ligne : le lot reste
/// alors dans son dernier état enregistré sur le serveur.
abstract class BatchBackend {
  /// [fingerprints] : empreintes des images, mémorisées comme cartes
  /// d'étudiant (refus d'en faire des cartes de visite).
  Future<void> submit({
    required String batchId,
    required String ownerUid,
    required String ownerName,
    required Map<String, dynamic> content,
    List<String> fingerprints = const [],
  });

  /// Trace une sortie du PDF ([channel] : enregistrement, partage, copie).
  /// À appeler AVANT que le fichier quitte l'application.
  Future<void> recordExport(
    String batchId, {
    required String channel,
    required String uid,
    required String username,
  });

  Future<ReprintApproval> readApproval(String batchId);

  /// L'image est-elle déjà passée dans un lot de cartes d'étudiant ?
  Future<bool> isStudentImage(String fingerprint);

  Future<void> setStatus(
    String batchId, {
    required BatchStatus from,
    required BatchStatus to,
    Map<String, dynamic> extra = const {},
  });

  Future<ChunkOutcome> confirmChunk(
    String batchId, {
    required String actorUid,
    int maxCards = FirestoreBatchBackend.maxCardsPerChunk,
  });

  Future<void> addReasons(String batchId, Map<String, String> reasons);

  Future<String?> readStatus(String batchId);

  /// Publie le rapport final ; `false` s'il l'était déjà.
  Future<bool> publishFinalReport(String batchId, {required String actorUid});

  Future<void> recordDuplication({
    required int copies,
    required String fingerprint,
    required String reason,
    required String uid,
    required String username,
  });

  Future<void> logImpression({
    required String batchId,
    required int count,
    required String uid,
    required String username,
  });
}

class FirestoreBatchBackend implements BatchBackend {
  /// Limite imposée par les règles (nombre d'accès get/exists par requête).
  static const int maxCardsPerChunk = 6;

  static const _timeout = Duration(seconds: 20);

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  OrgPaths get _org => OrgPaths.current;

  JsonDocument _batch(String id) => _org.batches.doc(id);

  /// Cartes sorties sur la période en cours, lues dans [tx].
  Future<OfferStatus> _offerStatus(
    Transaction tx,
    Map<String, dynamic>? organisation,
  ) async {
    final now = DateTime.now();
    final offer = Offer.fromOrganisation(organisation);
    if (offer == null) return OfferStatus(null, 0, now);
    final usage = (await tx.get(_org.usage.doc(offer.usageId(now)))).data();
    return OfferStatus(offer, (usage?['exported'] as num? ?? 0).toInt(), now);
  }

  /// Transaction qui garde le motif d'un refus : sur le web, Firestore ne
  /// rend pas l'exception Dart telle quelle.
  Future<T> _transaction<T>(Future<T> Function(Transaction tx) body) async {
    BatchException? refused;
    try {
      return await _db.runTransaction((tx) async {
        refused = null;
        try {
          return await body(tx);
        } on BatchException catch (e) {
          refused = e;
          rethrow;
        }
      }, timeout: _timeout);
    } catch (_) {
      final reason = refused;
      if (reason != null) throw reason;
      rethrow;
    }
  }

  @override
  Future<void> submit({
    required String batchId,
    required String ownerUid,
    required String ownerName,
    required Map<String, dynamic> content,
    List<String> fingerprints = const [],
  }) {
    return _transaction((tx) async {
      final ref = _batch(batchId);
      final snap = await tx.get(ref);
      final org = (await tx.get(_org.organisation)).data();
      final offer = await _offerStatus(tx, org);
      final periods = RetentionPeriods.fromOrganisation(org);
      final cardsExpireAt =
          snap.data()?['cardsExpireAt'] as Timestamp? ?? periods.cardEnd;
      if (snap.exists) {
        // Lot déjà connu du serveur (nouvelle validation ou réponse perdue).
        final status = snap.data()?['status'];
        if (status != BatchStatus.brouillon.value) {
          throw BatchException(
            'Le lot est deja a l\'etat « ${BatchStatus.tryParse(status as String?)?.label ?? status} ».',
          );
        }
        final refusal = offer.resubmitRefusal(
          List<String>.from(snap.data()!['itemKeys'] as List),
          List<String>.from(content['itemKeys'] as List),
        );
        if (refusal != null) throw BatchException(refusal);
        tx.update(ref, {
          ...content,
          'status': BatchStatus.controle.value,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        final refusal = offer.newBatchRefusal;
        if (refusal != null) throw BatchException(refusal);
        tx.set(ref, {
          ...content,
          'ownerUid': ownerUid,
          'ownerName': ownerName,
          'status': BatchStatus.controle.value,
          'confirmedKeys': <String>[],
          'confirmedCount': 0,
          'exportCount': 0,
          'exportedKeys': <String>[],
          'exportedSha256': '',
          'toReview': false,
          'lateReasons': false,
          'approvals': <String, dynamic>{},
          'refusals': <String, dynamic>{},
          'expireAt': periods.journalEnd,
          'cardsExpireAt': cardsExpireAt,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      for (final fingerprint in fingerprints.toSet()) {
        tx.set(_org.studentImages.doc(fingerprint), {
          'batchId': batchId,
          'createdAt': FieldValue.serverTimestamp(),
          'expireAt': cardsExpireAt,
        });
      }
    });
  }

  @override
  Future<void> recordExport(
    String batchId, {
    required String channel,
    required String uid,
    required String username,
  }) {
    return _transaction((tx) async {
      final ref = _batch(batchId);
      final b = (await tx.get(ref)).data();
      if (b == null) throw const BatchException('Lot introuvable.');
      final event = _org.exportEvents.doc();
      final exported = List<String>.from(b['exportedKeys'] as List).toSet();
      final itemKeys = List<String>.from(b['itemKeys'] as List);
      // Une carte déjà sortie de ce lot n'est jamais recomptée.
      final fresh = itemKeys.where((k) => !exported.contains(k)).length;
      String? usageId;
      if (fresh > 0) {
        final offer = Offer.fromOrganisation(
          (await tx.get(_org.organisation)).data(),
        );
        if (offer == null) {
          throw const BatchException('Aucune offre active.');
        }
        usageId = offer.usageId(DateTime.now());
        final usage = _org.usage.doc(usageId);
        final before = ((await tx.get(usage)).data()?['exported'] as num? ?? 0)
            .toInt();
        tx.set(usage, {
          'exported': before + fresh,
          'lastBatchId': batchId,
          'lastExportId': event.id,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      tx.set(event, {
        'batchId': batchId,
        'operatorUid': uid,
        'operatorName': username,
        'channel': channel,
        'cardCount': b['cardCount'],
        'pdfSha256': b['pdfSha256'],
        'expireAt': b['expireAt'],
        'createdAt': FieldValue.serverTimestamp(),
      });
      tx.update(ref, {
        'exportCount': (b['exportCount'] as num).toInt() + 1,
        'exportedKeys': {...exported, ...itemKeys}.toList(),
        'usageId': ?usageId,
        'exportedSha256': b['pdfSha256'],
        'lastExportId': event.id,
        'lastExportedAt': FieldValue.serverTimestamp(),
        'toReview': true,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  @override
  Future<ReprintApproval> readApproval(String batchId) async {
    const server = GetOptions(source: Source.server);
    final batch = (await _batch(batchId).get(server)).data();
    if (batch == null || (batch['reasons'] as Map? ?? {}).isEmpty) {
      return const ReprintApproval();
    }
    final org = (await _org.organisation.get(server)).data();
    return org?['reprintApproval'] == true
        ? ReprintApproval.of(batch)
        : const ReprintApproval();
  }

  @override
  Future<bool> isStudentImage(String fingerprint) async =>
      (await _org.studentImages
              .doc(fingerprint)
              .get(const GetOptions(source: Source.server)))
          .exists;

  @override
  Future<void> setStatus(
    String batchId, {
    required BatchStatus from,
    required BatchStatus to,
    Map<String, dynamic> extra = const {},
  }) {
    return _transaction((tx) async {
      final ref = _batch(batchId);
      final snap = await tx.get(ref);
      final current = snap.data()?['status'] as String?;
      if (current != from.value) {
        throw BatchException(
          "Le lot a change d'etat sur le serveur "
          '(${BatchStatus.tryParse(current)?.label ?? 'introuvable'}).',
        );
      }
      if (to == BatchStatus.annule &&
          (snap.data()?['exportCount'] as num? ?? 0) > 0 &&
          '${extra['cancelReason'] ?? ''}'.trim().length < 3) {
        throw const BatchException(cancelReasonRequired);
      }
      tx.update(ref, {
        ...extra,
        'status': to.value,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  @override
  Future<ChunkOutcome> confirmChunk(
    String batchId, {
    required String actorUid,
    int maxCards = maxCardsPerChunk,
  }) {
    return _transaction((tx) async {
      final batchRef = _batch(batchId);
      final batchSnap = await tx.get(batchRef);
      final b = batchSnap.data();
      if (b == null) throw const BatchException('Lot introuvable.');
      final statusBefore = BatchStatus.tryParse(b['status'] as String?);
      if (statusBefore == null || !BatchStateMachine.canConfirm(statusBefore)) {
        throw BatchException(
          'Confirmation impossible depuis « ${statusBefore?.label ?? b['status']} ».',
        );
      }
      final itemKeys = List<String>.from(b['itemKeys'] as List);
      final confirmed = List<String>.from(b['confirmedKeys'] as List? ?? []);
      final reasons = Map<String, dynamic>.from(b['reasons'] as Map? ?? {});
      final items = [
        for (final raw in b['items'] as List) Map<String, dynamic>.from(raw),
      ];
      final pending = itemKeys
          .where((k) => !confirmed.contains(k))
          .take(maxCards)
          .toList();

      // Lectures (toutes avant les écritures).
      final cardSnaps = [
        for (final key in pending) await tx.get(_org.cards.doc(key)),
      ];

      String valueOf(String key) =>
          items.firstWhere((i) => i['key'] == key)['value'] as String;

      final conflicts = <String>[];
      for (var i = 0; i < pending.length; i++) {
        final printCount =
            (cardSnaps[i].data()?['printCount'] as num?)?.toInt() ?? 0;
        final reason = (reasons[pending[i]] as String? ?? '').trim();
        if (printCount > 0 && reason.isEmpty) {
          conflicts.add(pending[i]);
        }
      }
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

      final now = FieldValue.serverTimestamp();
      var reprints = 0;
      for (var i = 0; i < pending.length; i++) {
        final key = pending[i];
        final card = cardSnaps[i].data();
        final before = (card?['printCount'] as num?)?.toInt() ?? 0;
        final reprint = before > 0;
        if (reprint) reprints++;
        tx.set(_org.cards.doc(key), {
          'idType': items.firstWhere((it) => it['key'] == key)['idType'],
          'printCount': before + 1,
          if (card == null)
            'firstPrintedAt': now
          else if (card['firstPrintedAt'] != null)
            'firstPrintedAt': card['firstPrintedAt'],
          'lastPrintedAt': now,
          'lastPrintedByUid': b['ownerUid'],
          'lastPrintedByName': b['ownerName'],
          'lastBatchId': batchId,
          'hasOperator': true,
          'expireAt': b['cardsExpireAt'],
        });
        tx.set(_org.printEvents.doc('${batchId}_$key'), {
          'batchId': batchId,
          'cardKey': key,
          'idType': items.firstWhere((it) => it['key'] == key)['idType'],
          'value': valueOf(key),
          'kind': reprint ? 'reprint' : 'print',
          'reason': reprint ? (reasons[key] as String).trim() : '',
          'printIndex': before + 1,
          'operatorUid': b['ownerUid'],
          'operatorName': b['ownerName'],
          'confirmedByUid': actorUid,
          'createdAt': now,
          'expireAt': b['expireAt'],
        });
      }

      final allConfirmed = [...confirmed, ...pending];
      final complete = allConfirmed.length == itemKeys.length;
      tx.update(batchRef, {
        'confirmedKeys': allConfirmed,
        'confirmedCount': allConfirmed.length,
        'status': complete
            ? BatchStatus.impressionConfirmee.value
            : BatchStatus.confirmationEnCours.value,
        'updatedAt': now,
        if (complete) 'confirmedAt': now,
        if (complete) 'confirmedByUid': actorUid,
        // Reste à vérifier par un admin (miroir de confirmChunkOk).
        if (complete)
          'toReview':
              !allConfirmed.toSet().containsAll(
                List<String>.from(b['exportedKeys'] as List),
              ) ||
              b['lateReasons'] == true ||
              b['mismatchCount'] != 0,
      });
      if (complete) {
        // Rapport d'audit : même transaction que la confirmation complète.
        tx.set(_org.reports.doc('${batchId}_audit'), {
          'batchId': batchId,
          'kind': 'audit',
          'ownerUid': b['ownerUid'],
          'ownerName': b['ownerName'],
          'createdByUid': actorUid,
          'createdAt': now,
          'expireAt': b['expireAt'],
          'seenBy': <String>[],
        });
      }
      return ChunkOutcome(
        complete: complete,
        printed: pending.length,
        reprints: reprints,
        conflicts: const [],
        confirmedBefore: confirmed.length,
        statusBefore: statusBefore,
        cardCount: itemKeys.length,
      );
    });
  }

  @override
  Future<void> addReasons(String batchId, Map<String, String> added) {
    return _transaction((tx) async {
      final ref = _batch(batchId);
      final snap = await tx.get(ref);
      final reasons = Map<String, dynamic>.from(
        snap.data()?['reasons'] as Map? ?? {},
      );
      final fresh = {
        for (final e in added.entries)
          if (!reasons.containsKey(e.key)) e.key: e.value.trim(),
      };
      if (fresh.isEmpty) return;
      // FieldPath : une clé de carte peut contenir un « . ».
      final data = <Object, Object?>{
        for (final e in fresh.entries) FieldPath(['reasons', e.key]): e.value,
        'reprintCount': reasons.length + fresh.length,
        'lateReasons': true,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      tx.update(ref, data);
    });
  }

  @override
  Future<String?> readStatus(String batchId) async {
    final snap = await _batch(
      batchId,
    ).get(const GetOptions(source: Source.server));
    return snap.data()?['status'] as String?;
  }

  @override
  Future<bool> publishFinalReport(String batchId, {required String actorUid}) {
    return _transaction((tx) async {
      final reportRef = _org.reports.doc('${batchId}_final');
      final existing = await tx.get(reportRef);
      if (existing.exists) return false;
      final batch = (await tx.get(_batch(batchId))).data();
      if (batch == null) throw const BatchException('Lot introuvable.');
      tx.set(reportRef, {
        'batchId': batchId,
        'kind': 'final',
        'ownerUid': batch['ownerUid'],
        'ownerName': batch['ownerName'],
        'createdByUid': actorUid,
        'createdAt': FieldValue.serverTimestamp(),
        'expireAt': batch['expireAt'],
        'seenBy': <String>[],
      });
      return true;
    });
  }

  @override
  Future<void> recordDuplication({
    required int copies,
    required String fingerprint,
    required String reason,
    required String uid,
    required String username,
  }) {
    final eventRef = _org.duplicationEvents.doc();
    // Transaction (et non écriture simple) : échoue hors ligne au lieu
    // d'être mise en file, pour ne jamais générer de PDF non tracé.
    return _transaction((tx) async {
      final org = (await tx.get(_org.organisation)).data();
      final closed = OfferStatus(
        Offer.fromOrganisation(org),
        0,
        DateTime.now(),
      ).closedReason;
      if (closed != null) throw BatchException(closed);
      final end = RetentionPeriods.fromOrganisation(org).journalEnd;
      tx.set(eventRef, {
        'expireAt': end,
        'operatorUid': uid,
        'operatorName': username,
        'copies': copies,
        'fingerprint': fingerprint,
        'reason': reason,
        'createdAt': FieldValue.serverTimestamp(),
      });
      tx.set(_org.activityFeed.doc(), {
        'expireAt': end,
        'userId': uid,
        'username': username,
        'action': 'Duplication',
        'details': '$copies copies d\'une carte de visite - motif : $reason',
        'count': copies,
        'timestamp': FieldValue.serverTimestamp(),
        'refId': eventRef.id,
      });
    });
  }

  @override
  Future<void> logImpression({
    required String batchId,
    required int count,
    required String uid,
    required String username,
  }) async {
    final periods = RetentionPeriods.fromOrganisation(
      (await _org.organisation.get()).data(),
    );
    await _org.activityFeed.add({
      'expireAt': periods.journalEnd,
      'userId': uid,
      'username': username,
      'action': 'Impression',
      'details': 'Lot $batchId confirme : $count carte(s).',
      'count': count,
      'timestamp': FieldValue.serverTimestamp(),
      'refId': batchId,
    });
  }
}
