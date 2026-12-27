import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

typedef JsonCollection = CollectionReference<Map<String, dynamic>>;
typedef JsonDocument = DocumentReference<Map<String, dynamic>>;

/// SEUL endroit qui connaît les chemins Firestore (contrôlé par
/// test/org_paths_test.dart). Toutes les données métier sont sous
/// `orgs/{orgId}` : un écran ne peut pas en sortir par erreur, et les règles
/// refuseraient l'accès.
class OrgPaths {
  final String orgId;

  const OrgPaths(this.orgId);

  static String? _currentOrgId;

  /// Choisi par AuthService à l'ouverture et à la fermeture de la session.
  static void use(String? orgId) =>
      _currentOrgId = (orgId == null || orgId.isEmpty) ? null : orgId;

  @visibleForTesting
  static String? get currentOrgId => _currentOrgId;

  /// Organisation de la session. Un écran la garde dans un champ : elle ne
  /// change pas pendant sa durée de vie.
  static OrgPaths get current {
    final orgId = _currentOrgId;
    if (orgId == null) throw StateError('Aucune organisation ouverte.');
    return OrgPaths(orgId);
  }

  JsonDocument get organisation => RootPaths.organisations.doc(orgId);

  JsonCollection get members => organisation.collection('members');
  JsonCollection get usernames => organisation.collection('usernames');
  JsonCollection get invitations => organisation.collection('invitations');
  JsonCollection get batches => organisation.collection('batches');
  JsonCollection get cards => organisation.collection('cards');
  JsonCollection get printEvents => organisation.collection('print_events');
  JsonCollection get exportEvents => organisation.collection('export_events');
  JsonCollection get studentImages => organisation.collection('student_images');
  JsonCollection get duplicationEvents =>
      organisation.collection('duplication_events');
  JsonCollection get reports => organisation.collection('reports');
  JsonCollection get activityFeed => organisation.collection('activity_feed');

  /// Cartes sorties par période, et historique des réglages d'offre.
  JsonCollection get usage => organisation.collection('usage');
  JsonCollection get offerEvents => organisation.collection('offer_events');
}

/// Tailles des listes. Les règles refusent toute liste sans limite ou de plus
/// de 500 documents : une erreur ne peut pas faire exploser les lectures.
class ReadLimits {
  ReadLimits._();

  /// Lots, organisations : une page, puis « Voir plus ».
  static const page = 20;
  static const invitations = 50;
  static const members = 200;

  /// Maximum des règles : tableau de bord et cartes d'un lot (200 au plus).
  static const max = 500;
}

/// Documents hors organisation.
class RootPaths {
  RootPaths._();

  static FirebaseFirestore get _db => FirebaseFirestore.instance;

  static JsonCollection get organisations => _db.collection('orgs');

  /// Organisation d'un compte : `users/{uid}`.
  static JsonDocument account(String uid) => _db.collection('users').doc(uid);

  /// Existe seulement pour un super-admin.
  static JsonDocument platformAdmin(String uid) =>
      _db.collection('platform_admins').doc(uid);

  /// Erreurs imprévues, sans donnée de client (voir CrashReporter).
  static JsonCollection get crashReports => _db.collection('crash_reports');
}
