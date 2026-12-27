import 'package:cloud_firestore/cloud_firestore.dart';

import 'org_paths.dart';

/// Durées de conservation d'une organisation (miroir de `retentionOk` dans
/// firestore.rules). Chaque document reçoit sa date de fin (`expireAt`) à la
/// création ; Firestore le supprime ensuite lui-même (TTL,
/// firestore.indexes.json). Une nouvelle durée ne vaut que pour la suite.
class RetentionPeriods {
  static const journalChoices = [120, 180, 365, 730];
  static const cardChoices = [365, 730, 1095];

  /// Lots, sorties, impressions, duplications, rapports et journal.
  final int journalDays;

  /// Historique anti-réimpression, au moins aussi long que les journaux.
  final int cardDays;

  const RetentionPeriods({this.journalDays = 120, this.cardDays = 365});

  factory RetentionPeriods.fromOrganisation(Map<String, dynamic>? data) =>
      RetentionPeriods(
        journalDays: (data?['journalDays'] as num?)?.toInt() ?? 120,
        cardDays: (data?['cardDays'] as num?)?.toInt() ?? 365,
      );

  bool get isValid =>
      journalChoices.contains(journalDays) &&
      cardChoices.contains(cardDays) &&
      cardDays >= journalDays;

  /// Lit les durées dans [tx], avant toute écriture de cette transaction.
  static Future<RetentionPeriods> read(Transaction tx, OrgPaths org) async =>
      RetentionPeriods.fromOrganisation(
        (await tx.get(org.organisation)).data(),
      );

  Timestamp get journalEnd => _end(journalDays);
  Timestamp get cardEnd => _end(cardDays);

  static Timestamp _end(int days) =>
      Timestamp.fromDate(DateTime.now().add(Duration(days: days)));

  /// « 120 jours », « 1 an », « 3 ans ».
  static String label(int days) => days % 365 != 0
      ? '$days jours'
      : days == 365
      ? '1 an'
      : '${days ~/ 365} ans';
}
