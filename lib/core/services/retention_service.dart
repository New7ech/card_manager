import 'package:cloud_firestore/cloud_firestore.dart';

import 'auth_service.dart';
import 'org_paths.dart';
import 'role_policy.dart';

/// Rétention des données (décision : 4 mois), formule gratuite : la purge
/// est faite par l'application d'un administrateur à l'ouverture du panneau
/// d'administration (pas de tâche serveur). Les règles Firestore n'autorisent
/// la suppression qu'aux admins et seulement pour les données de plus de
/// 120 jours.
///
/// - Supprimés : lots, événements d'impression et de duplication, rapports,
///   flux d'activité.
/// - Conservé sans limite : pour chaque carte, l'identifiant, le nombre
///   d'impressions et les dates ; l'opérateur et le lot sont effacés.
class RetentionService {
  static final RetentionService instance = RetentionService._();
  RetentionService._();

  static const int retentionDays = 120;

  // Marge d'un jour : l'horloge du téléphone peut différer de celle du
  // serveur, qui seule fait foi dans les règles.
  static const int _marginDays = 1;
  static const int _page = 200;

  /// Organisations déjà purgées depuis le lancement de l'application.
  final Set<String> _done = {};

  /// Purge une fois par session. N'échoue jamais (nouvelle tentative à la
  /// prochaine ouverture). Retourne le nombre de documents traités.
  Future<int> purgeExpiredOncePerSession() async {
    if (!RolePolicy.can(
      AuthService.instance.currentUser?.role,
      AppAction.administration,
    )) {
      return 0;
    }
    final org = OrgPaths.current;
    if (!_done.add(org.orgId)) return 0;
    try {
      return await _purge(org);
    } catch (_) {
      _done.remove(org.orgId);
      return 0;
    }
  }

  Future<int> _purge(OrgPaths org) async {
    final db = FirebaseFirestore.instance;
    final cutoff = Timestamp.fromDate(
      DateTime.now().subtract(
        const Duration(days: retentionDays + _marginDays),
      ),
    );
    var total = 0;

    final purged = [
      (org.batches, 'updatedAt'),
      (org.printEvents, 'createdAt'),
      (org.duplicationEvents, 'createdAt'),
      (org.reports, 'createdAt'),
      (org.activityFeed, 'timestamp'),
    ];
    for (final (collection, field) in purged) {
      for (var round = 0; round < 10; round++) {
        final snap = await collection
            .where(field, isLessThan: cutoff)
            .limit(_page)
            .get();
        if (snap.docs.isEmpty) break;
        final batch = db.batch();
        for (final doc in snap.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
        total += snap.docs.length;
      }
    }

    for (var round = 0; round < 10; round++) {
      final snap = await org.cards
          .where('hasOperator', isEqualTo: true)
          .where('lastPrintedAt', isLessThan: cutoff)
          .limit(_page)
          .get();
      if (snap.docs.isEmpty) break;
      final batch = db.batch();
      for (final doc in snap.docs) {
        batch.update(doc.reference, {
          'hasOperator': false,
          'lastPrintedByUid': FieldValue.delete(),
          'lastPrintedByName': FieldValue.delete(),
          'lastBatchId': FieldValue.delete(),
        });
      }
      await batch.commit();
      total += snap.docs.length;
    }
    return total;
  }
}
