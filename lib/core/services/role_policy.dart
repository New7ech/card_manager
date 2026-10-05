// Politique des rôles : source unique des droits côté client.
// Les règles Firestore (firestore.rules) appliquent la même matrice ;
// toute modification doit être reportée aux deux endroits.

/// Rôles reconnus. Toute autre valeur (absente, vide, inconnue) = aucun accès.
enum AppRole {
  admin('admin', 'Administrateur'),
  imprimerie('imprimerie', 'Imprimerie'),
  user('user', 'Utilisateur');

  final String value;
  final String label;

  const AppRole(this.value, this.label);

  /// Retourne le rôle correspondant, ou `null` si la valeur est absente ou inconnue.
  static AppRole? tryParse(String? raw) {
    for (final role in AppRole.values) {
      if (role.value == raw) return role;
    }
    return null;
  }
}

/// Actions métier soumises à contrôle de rôle.
enum AppAction {
  /// « Classer carte d'étudiant » : import, identification, lot, PDF.
  classerCarteEtudiant,

  /// « Classer carte de visite » : duplication d'une carte en N exemplaires.
  classerCarteVisite,

  /// « Scanner PDF de cartes » : extraction OCR des noms depuis un PDF.
  scannerPdf,

  /// Zone de maintenance : nettoyage des doublons.
  maintenance,

  /// Panneau d'administration : utilisateurs, rôles, destinataires, historiques.
  administration,
}

/// Levée lorsqu'une action est tentée sans le rôle requis.
class AccessDeniedException implements Exception {
  final String message;

  const AccessDeniedException(this.message);

  @override
  String toString() => message;
}

class RolePolicy {
  RolePolicy._();

  static const String noRoleMessage =
      "Aucun role n'est attribue a votre compte. Contactez un administrateur.";

  static const Map<AppRole, Set<AppAction>> _permissions = {
    AppRole.admin: {
      AppAction.classerCarteEtudiant,
      AppAction.classerCarteVisite,
      AppAction.scannerPdf,
      AppAction.maintenance,
      AppAction.administration,
    },
    AppRole.imprimerie: {AppAction.classerCarteVisite},
    AppRole.user: {AppAction.classerCarteEtudiant, AppAction.scannerPdf},
  };

  /// Vrai si le rôle brut [rawRole] autorise [action]. Rôle inconnu = refus.
  static bool can(String? rawRole, AppAction action) {
    final role = AppRole.tryParse(rawRole);
    if (role == null) return false;
    return _permissions[role]!.contains(action);
  }

  /// Lève [AccessDeniedException] si [rawRole] n'autorise pas [action].
  static void require(String? rawRole, AppAction action) {
    if (AppRole.tryParse(rawRole) == null) {
      throw const AccessDeniedException(noRoleMessage);
    }
    if (!can(rawRole, action)) {
      throw const AccessDeniedException(
        "Votre role ne permet pas d'effectuer cette action.",
      );
    }
  }

  /// Vérifie un changement de rôle avant l'écriture.
  /// Retourne un message d'erreur, ou `null` si la demande est recevable.
  /// La transaction de AuthService.changeUserRole et les règles Firestore
  /// refont ces vérifications : ce contrôle client n'est qu'un confort
  /// d'interface.
  static String? validateRoleChange({
    required String? actorRole,
    required String actorUid,
    required String targetUid,
    required String? currentTargetRole,
    required String newRole,
    required int activeAdminCount,
  }) {
    if (!can(actorRole, AppAction.administration)) {
      return 'Seul un administrateur peut modifier les roles.';
    }
    if (actorUid == targetUid) {
      return 'Vous ne pouvez pas modifier votre propre role.';
    }
    if (AppRole.tryParse(newRole) == null) {
      return 'Role inconnu : $newRole.';
    }
    if (currentTargetRole == newRole) {
      return 'Cet utilisateur a deja ce role.';
    }
    if (currentTargetRole == AppRole.admin.value &&
        newRole != AppRole.admin.value &&
        activeAdminCount <= 1) {
      return 'Impossible de retrograder le dernier administrateur.';
    }
    return null;
  }
}
