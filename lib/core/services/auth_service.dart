import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as firebase_auth;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'account_identity.dart';
import 'admin_actions.dart';
import 'app_environment.dart';
import 'database_service.dart';
import 'firestore_cache.dart';
import 'last_organisation.dart';
import 'org_paths.dart';
import 'private_pdfs.dart';
import 'retention.dart';
import 'role_policy.dart';
import 'student_draft_store.dart';

class AuthResult {
  final bool success;
  final String message;
  final User? user;

  AuthResult({required this.success, required this.message, this.user});
}

class _RoleChangeException implements Exception {
  final String message;

  const _RoleChangeException(this.message);
}

class _ProfileException implements Exception {
  final String message;

  const _ProfileException(this.message);
}

/// Session impossible à ouvrir : message affiché par SessionGate.
class SessionException implements Exception {
  final String message;

  const SessionException(this.message);
}

class AuthService {
  static final AuthService instance = AuthService._internal();
  AuthService._internal();

  // Accès paresseux : le singleton peut être instancié (tests, écrans) sans
  // qu'une application Firebase soit initialisée.
  firebase_auth.FirebaseAuth get _auth => firebase_auth.FirebaseAuth.instance;
  FirebaseFirestore get _firestore => FirebaseFirestore.instance;
  late final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: ['email'],
    serverClientId: AppEnvironment.current.googleServerClientId,
  );

  User? _currentUser;
  User? get currentUser => _currentUser;

  final StreamController<User?> _profileController =
      StreamController<User?>.broadcast();

  /// Émet le profil courant à chaque changement (rôle, statut, connexion,
  /// déconnexion). Les écrans s'y abonnent pour se reconstruire en temps réel.
  Stream<User?> get profileChanges => _profileController.stream;

  void _setCurrentUser(User? user) {
    _currentUser = user;
    OrgPaths.use(user?.orgId);
    _profileController.add(user);
  }

  /// Réservé aux tests : injecte un profil sans passer par Firebase.
  @visibleForTesting
  void setCurrentUserForTest(User? user) => _setCurrentUser(user);

  /// Met à jour le profil courant à partir de la fiche `members/{uid}`
  /// reçu en temps réel. Retourne l'ancien rôle si le rôle a changé.
  ({bool roleChanged, String previousRole}) applyProfileSnapshot(
    String uid,
    Map<String, dynamic> data,
  ) {
    final previous = _currentUser;
    // Fiche reçue après la déconnexion : ne rouvre pas la session.
    if (previous == null || previous.id != uid) {
      return (roleChanged: false, previousRole: '');
    }
    final updated = _userFromFirestore(uid, previous.orgId, data);
    final roleChanged = previous.role != updated.role;
    if (roleChanged ||
        previous.status != updated.status ||
        previous.username != updated.username) {
      _setCurrentUser(updated);
    }
    return (roleChanged: roleChanged, previousRole: previous.role);
  }

  /// Contrôle de rôle à appeler en tête de chaque méthode métier.
  /// Lève [AccessDeniedException] si le profil courant n'autorise pas [action].
  void requirePermission(AppAction action) {
    final user = _currentUser;
    if (user == null) {
      throw const AccessDeniedException('Aucune session active.');
    }
    if (user.status != 'active') {
      throw const AccessDeniedException('Compte inactif.');
    }
    RolePolicy.require(user.role, action);
  }

  /// Change le rôle d'un autre utilisateur (admin uniquement).
  /// Transaction Firestore : l'appelant et la cible sont relus au moment de
  /// l'écriture. Si deux admins se rétrogradent mutuellement en même temps,
  /// la seconde transaction relit un appelant qui n'est plus admin et échoue :
  /// il reste toujours au moins un administrateur. Les règles Firestore
  /// refusent en plus toute modification de son propre rôle et tout rôle
  /// inconnu.
  Future<AuthResult> changeUserRole({
    required String targetUid,
    required String? currentTargetRole,
    required String newRole,
    required int activeAdminCount,
  }) async {
    final actor = _currentUser;
    final localError = RolePolicy.validateRoleChange(
      actorRole: actor?.role,
      actorUid: actor?.id ?? '',
      targetUid: targetUid,
      currentTargetRole: currentTargetRole,
      newRole: newRole,
      activeAdminCount: activeAdminCount,
    );
    if (localError != null || actor == null) {
      return AuthResult(
        success: false,
        message: localError ?? 'Aucune session active.',
      );
    }

    try {
      await _firestore.runTransaction((tx) async {
        final actorSnap = await tx.get(_usersCollection.doc(actor.id));
        final targetSnap = await tx.get(_usersCollection.doc(targetUid));
        final actorData = actorSnap.data() ?? {};
        final targetData = targetSnap.data();
        if (actorData['role'] != AppRole.admin.value ||
            actorData['status'] != 'active') {
          throw const _RoleChangeException(
            'Seul un administrateur actif peut modifier les roles.',
          );
        }
        if (targetData == null) {
          throw const _RoleChangeException('Utilisateur introuvable.');
        }
        final end = await AdminActions.journalEnd(tx);
        final targetName = targetData['username'] ?? targetUid;
        // Rôle et trace dans la même transaction (exigé par les règles).
        AdminActions.write(
          tx,
          target: _usersCollection.doc(targetUid),
          data: {'role': newRole},
          expireAt: end,
          action: 'Modif Role',
          details: 'Role de $targetName change en : $newRole',
        );
      }, timeout: const Duration(seconds: 20));
      return AuthResult(success: true, message: 'Role mis a jour.');
    } on _RoleChangeException catch (e) {
      return AuthResult(success: false, message: e.message);
    } on FirebaseException catch (e) {
      return AuthResult(
        success: false,
        message: e.code == 'permission-denied'
            ? 'Modification du role refusee par les regles de securite.'
            : 'Modification du role impossible. Verifiez la connexion internet.',
      );
    } catch (_) {
      return AuthResult(
        success: false,
        message:
            'Modification du role impossible. Verifiez la connexion internet.',
      );
    }
  }

  CollectionReference<Map<String, dynamic>> get _usersCollection =>
      OrgPaths.current.members;

  Future<void> syncActivityToFirestore(
    String action,
    String details,
    int count,
  ) async {
    final firebaseUser = _auth.currentUser;
    if (firebaseUser == null) return;

    // Impressions et duplications sont calculées à partir des lots et du
    // journal (jamais de compteurs client) ; seul l'OCR de maintenance reste
    // compté ici.
    final statField = switch (action) {
      'OCR' => 'stats.ocr',
      _ => null,
    };
    if (statField == null) return;

    final username =
        _currentUser?.username ??
        firebaseUser.displayName ??
        firebaseUser.email?.split('@').first ??
        'Utilisateur';

    try {
      await _usersCollection.doc(firebaseUser.uid).update({
        statField: FieldValue.increment(count),
        'stats.lastActivityAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('Synchronisation stats Firestore impossible : $e');
    }

    try {
      final org = OrgPaths.current;
      final periods = RetentionPeriods.fromOrganisation(
        (await org.organisation.get()).data(),
      );
      await org.activityFeed.add({
        'expireAt': periods.journalEnd,
        'userId': firebaseUser.uid,
        'username': username,
        'action': action,
        'details': details,
        'count': count,
        'timestamp': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('Publication activity_feed impossible : $e');
    }
  }

  // ── Connexion ───────────────────────────────────────────────────────────

  /// Entrée à écrire dans le journal local à l'ouverture de la session.
  ({String action, String details})? _pendingLog;

  /// [identifier] : email, ou nom d'utilisateur dans l'organisation [orgId].
  /// La session elle-même est ouverte par SessionGate ([openSession]).
  Future<AuthResult> login({
    required String identifier,
    required String orgId,
    required String password,
  }) async {
    final email = loginEmail(identifier: identifier, orgId: orgId);
    if (email == null) {
      return AuthResult(
        success: false,
        message: identifier.contains('@')
            ? 'Adresse email invalide.'
            : "Nom d'utilisateur ou organisation invalide.",
      );
    }
    _pendingLog = (
      action: 'Connexion',
      details: 'Utilisateur connecte avec succes.',
    );
    await FirestoreCache.ready;
    try {
      await _auth.signInWithEmailAndPassword(email: email, password: password);
      return AuthResult(success: true, message: 'Connexion reussie.');
    } on firebase_auth.FirebaseAuthException catch (e) {
      _pendingLog = null;
      return AuthResult(success: false, message: _loginErrorMessage(e));
    } catch (_) {
      _pendingLog = null;
      return AuthResult(
        success: false,
        message: 'Connexion impossible. Veuillez reessayer.',
      );
    }
  }

  // ── Arrivée dans une organisation ───────────────────────────────────────

  /// Crée un compte et rejoint l'organisation de l'invitation. Sans [email],
  /// le compte n'a pas de « mot de passe oublié ».
  Future<AuthResult> joinWithNewAccount({
    required String invitation,
    required String username,
    required String password,
    String email = '',
  }) async {
    final invite = InviteCode.tryParse(invitation);
    final realEmail = email.trim();
    final error = invite == null
        ? "Code d'invitation invalide."
        : usernameError(username) ??
              passwordError(password) ??
              (realEmail.isNotEmpty && !isEmailValid(realEmail)
                  ? 'Adresse email invalide.'
                  : null);
    if (invite == null || error != null) {
      return AuthResult(success: false, message: error!);
    }

    await FirestoreCache.ready;
    final firebase_auth.User account;
    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: realEmail.isNotEmpty
            ? realEmail
            : technicalEmail(orgId: invite.orgId, username: username),
        password: password,
      );
      account = credential.user!;
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(
        success: false,
        message: _registerErrorMessage(e, withEmail: realEmail.isNotEmpty),
      );
    } catch (_) {
      return AuthResult(
        success: false,
        message: 'Creation du compte impossible. Veuillez reessayer.',
      );
    }

    final result = await _join(account, invite, username);
    if (!result.success) {
      // Refus certain : rien n'a été écrit. Le compte est retiré pour que
      // l'utilisateur puisse recommencer avec le même nom.
      await account.delete().catchError((_) {});
      await _auth.signOut().catchError((_) {});
    } else if (realEmail.isNotEmpty) {
      await account.sendEmailVerification().catchError((_) {});
    }
    return result;
  }

  /// Rejoint une organisation avec le compte déjà connecté (Google, ou
  /// inscription interrompue).
  Future<AuthResult> joinWithCurrentAccount({
    required String invitation,
    required String username,
  }) async {
    final account = _auth.currentUser;
    final invite = InviteCode.tryParse(invitation);
    if (account == null) {
      return AuthResult(success: false, message: 'Aucune session active.');
    }
    if (invite == null) {
      return AuthResult(success: false, message: "Code d'invitation invalide.");
    }
    final error = usernameError(username);
    if (error != null) return AuthResult(success: false, message: error);
    final expected = orgIdOfTechnicalEmail(account.email);
    if (expected != null &&
        account.email !=
            technicalEmail(orgId: invite.orgId, username: username)) {
      return AuthResult(
        success: false,
        message:
            "Ce compte a ete cree pour l'organisation « $expected » avec le "
            'nom « ${account.email!.split('@').first} ». Reprenez les memes, '
            'ou deconnectez-vous pour creer un autre compte.',
      );
    }
    return _join(account, invite, username);
  }

  /// Fiche de membre, nom réservé, invitation utilisée et `users/{uid}` dans
  /// UNE transaction, vérifiée par les règles. `success` vaut aussi pour une
  /// réponse perdue : SessionGate relit alors l'état réel.
  Future<AuthResult> _join(
    firebase_auth.User account,
    InviteCode invite,
    String rawUsername,
  ) async {
    final username = normalizeUsername(rawUsername);
    final org = OrgPaths(invite.orgId);
    final inviteRef = org.invitations.doc(invite.code);
    _pendingLog = (
      action: 'Inscription',
      details: "Arrivee dans l'organisation avec une invitation.",
    );
    // Motif gardé hors de la transaction : sur le web, Firestore ne rend pas
    // l'exception d'origine.
    String? refusal;
    Never refuse(String message) {
      refusal = message;
      throw _ProfileException(message);
    }

    try {
      await _firestore.runTransaction((tx) async {
        refusal = null;
        final data = (await tx.get(inviteRef)).data();
        if (data == null) {
          refuse("Code d'invitation inconnu.");
        }
        if (data['usedByUid'] != null) {
          refuse('Cette invitation a deja ete utilisee.');
        }
        final expiresAt = data['expiresAt'];
        if (expiresAt is! Timestamp ||
            expiresAt.toDate().isBefore(DateTime.now())) {
          refuse('Cette invitation a expire. Demandez-en une nouvelle.');
        }
        final now = FieldValue.serverTimestamp();
        tx.set(org.members.doc(account.uid), {
          'uid': account.uid,
          'username': username,
          'email': ?_realEmail(account),
          'role': data['role'],
          'status': 'active',
          'provider': _providerFromFirebaseUser(account),
          'inviteCode': invite.code,
          'createdAt': now,
          'lastLoginAt': now,
          'updatedAt': now,
        });
        tx.set(org.usernames.doc(username), {'uid': account.uid});
        tx.update(inviteRef, {'usedByUid': account.uid, 'usedAt': now});
        tx.set(RootPaths.account(account.uid), {
          'orgId': invite.orgId,
          'createdAt': now,
          'lastLoginAt': now,
        });
      }, timeout: const Duration(seconds: 20));
      return AuthResult(success: true, message: 'Bienvenue !');
    } catch (e) {
      final reason = refusal;
      if (reason != null) {
        _pendingLog = null;
        return AuthResult(success: false, message: reason);
      }
      if (e is FirebaseException && e.code == 'permission-denied') {
        _pendingLog = null;
        return AuthResult(
          success: false,
          message:
              "Ce nom d'utilisateur est deja pris dans cette organisation, ou "
              "l'invitation vient d'etre utilisee.",
        );
      }
      return _uncertainJoin;
    }
  }

  static final _uncertainJoin = AuthResult(
    success: true,
    message: 'Reponse du serveur perdue : verification en cours.',
  );

  // ── Session ─────────────────────────────────────────────────────────────

  /// Ouvre la session dans [orgId], l'organisation lue dans `users/{uid}`.
  /// Hors ligne, la fiche vient du cache Firestore : un opérateur peut
  /// préparer un brouillon sans connexion.
  Future<User> openSession(String orgId) async {
    final account = _auth.currentUser;
    if (account == null) throw const SessionException('Session fermee.');
    final Map<String, dynamic>? data;
    try {
      data = (await OrgPaths(orgId).members.doc(account.uid).get()).data();
    } on FirebaseException catch (e) {
      throw SessionException(_profileReadErrorMessage(e));
    }
    if (data == null) {
      throw const SessionException('Fiche de membre introuvable.');
    }
    final user = _userFromFirestore(account.uid, orgId, data);
    await DatabaseService.instance.openFor(orgId);
    // Déconnexion ou autre compte pendant les lectures.
    if (_auth.currentUser?.uid != account.uid) {
      throw const SessionException('Session fermee.');
    }
    _setCurrentUser(user);
    unawaited(LastOrganisation.save(orgId));
    if (user.status == 'active') unawaited(_refreshMember(orgId, account));

    final log = _pendingLog;
    _pendingLog = null;
    if (log != null) {
      await DatabaseService.instance.logActivity(
        user.username,
        log.action,
        log.details,
      );
    }
    return user;
  }

  Future<void> _refreshMember(String orgId, firebase_auth.User account) async {
    try {
      await OrgPaths(orgId).members.doc(account.uid).update({
        'email': ?_realEmail(account),
        'provider': _providerFromFirebaseUser(account),
        'lastLoginAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // Ne doit jamais bloquer une session valide.
    }
  }

  Future<void> logout() async {
    final user = _currentUser;
    if (user != null) {
      await DatabaseService.instance.logActivity(
        user.username,
        'Deconnexion',
        'Utilisateur deconnecte.',
      );
    }
    _pendingLog = null;
    if (!kIsWeb) {
      // Immédiat s'il n'y a rien à envoyer ; hors ligne, on n'attend pas.
      await _firestore
          .waitForPendingWrites()
          .timeout(const Duration(seconds: 2))
          .catchError((_) {});
    }
    _setCurrentUser(null);
    await _auth.signOut();
    await FirestoreCache.clearAfterLogout();
    if (!kIsWeb && AppEnvironment.current.googleSignInAvailable) {
      await _googleSignIn.signOut();
    }
  }

  // ── Mon compte ──────────────────────────────────────────────────────────

  /// Email réel du compte, ou `null` (compte par nom d'utilisateur seul).
  String? get accountEmail {
    final account = _auth.currentUser;
    return account == null ? null : _realEmail(account);
  }

  bool get accountEmailVerified => _auth.currentUser?.emailVerified ?? false;

  /// Faux pour un compte Google : son mot de passe est géré par Google.
  bool get hasPassword =>
      _auth.currentUser?.providerData.any((p) => p.providerId == 'password') ??
      false;

  /// « Mot de passe oublié » : message identique que le compte existe ou non.
  Future<AuthResult> sendPasswordReset(String email) async {
    if (!isEmailValid(email)) {
      return AuthResult(success: false, message: 'Adresse email invalide.');
    }
    try {
      await _auth.setLanguageCode('fr');
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on firebase_auth.FirebaseAuthException catch (e) {
      if (e.code == 'network-request-failed' || e.code == 'too-many-requests') {
        return AuthResult(success: false, message: _loginErrorMessage(e));
      }
    } catch (_) {
      return AuthResult(success: false, message: 'Envoi impossible.');
    }
    return AuthResult(
      success: true,
      message:
          'Si un compte utilise cette adresse, un message vient de lui etre '
          'envoye.',
    );
  }

  Future<firebase_auth.User> _reauthenticate(String password) async {
    final account = _auth.currentUser!;
    await account.reauthenticateWithCredential(
      firebase_auth.EmailAuthProvider.credential(
        email: account.email!,
        password: password,
      ),
    );
    return account;
  }

  Future<AuthResult> changePassword(
    String oldPassword,
    String newPassword,
  ) async {
    if (_auth.currentUser == null || !hasPassword) {
      return AuthResult(success: false, message: 'Aucune session active.');
    }
    final error = passwordError(newPassword);
    if (error != null) return AuthResult(success: false, message: error);
    try {
      final account = await _reauthenticate(oldPassword);
      await account.updatePassword(newPassword);
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _reauthErrorMessage(e));
    } catch (_) {
      return AuthResult(success: false, message: 'Modification impossible.');
    }
    await DatabaseService.instance.logActivity(
      _currentUser?.username ?? 'Utilisateur',
      'Changement MDP',
      'Mot de passe modifie avec succes.',
    );
    return AuthResult(success: true, message: 'Mot de passe modifie.');
  }

  /// Ajoute ou remplace l'email. Il ne change qu'après un clic sur le lien
  /// reçu à la nouvelle adresse : une faute de frappe ne bloque personne.
  Future<AuthResult> changeEmail(String password, String email) async {
    if (_auth.currentUser == null || !hasPassword) {
      return AuthResult(success: false, message: 'Aucune session active.');
    }
    if (!isEmailValid(email)) {
      return AuthResult(success: false, message: 'Adresse email invalide.');
    }
    try {
      final account = await _reauthenticate(password);
      await _auth.setLanguageCode('fr');
      await account.verifyBeforeUpdateEmail(email.trim());
      return AuthResult(
        success: true,
        message:
            'Ouvrez le lien envoye a cette adresse. Vous vous connecterez '
            'ensuite avec elle.',
      );
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _reauthErrorMessage(e));
    } catch (_) {
      return AuthResult(success: false, message: 'Modification impossible.');
    }
  }

  String _reauthErrorMessage(firebase_auth.FirebaseAuthException e) =>
      switch (e.code) {
        'wrong-password' ||
        'invalid-credential' => 'Mot de passe actuel incorrect.',
        'email-already-in-use' => 'Cette adresse est deja utilisee.',
        'network-request-failed' => 'Connexion internet requise.',
        _ => 'Modification impossible. Veuillez reessayer.',
      };

  /// `null` si l'utilisateur ferme la fenêtre Google.
  Future<firebase_auth.AuthCredential?> _googleCredential() async {
    final googleUser = await _googleSignIn.signIn();
    if (googleUser == null) return null;
    final googleAuth = await googleUser.authentication;
    return firebase_auth.GoogleAuthProvider.credential(
      accessToken: googleAuth.accessToken,
      idToken: googleAuth.idToken,
    );
  }

  /// Vrai pendant [deleteMyAccount] : le surveillant de session ne doit pas
  /// déconnecter le compte avant la suppression de son identifiant.
  bool get isDeletingAccount => _deletingAccount;
  bool _deletingAccount = false;

  /// Supprime le compte de l'utilisateur connecté : fiche fermée et email
  /// effacé (avec une trace), brouillon local, puis identifiant de connexion.
  /// [password] : inutile pour un compte Google.
  Future<AuthResult> deleteMyAccount(String password) async {
    final account = _auth.currentUser;
    if (account == null || _currentUser == null) {
      return AuthResult(success: false, message: 'Aucune session active.');
    }
    if (_currentUser!.role == AppRole.admin.value) {
      return AuthResult(
        success: false,
        message:
            "Un autre administrateur doit d'abord changer votre role : "
            "l'organisation garde toujours un administrateur.",
      );
    }
    try {
      if (hasPassword) {
        await _reauthenticate(password);
      } else if (kIsWeb) {
        await account.reauthenticateWithPopup(
          firebase_auth.GoogleAuthProvider(),
        );
      } else {
        final credential = await _googleCredential();
        if (credential == null) {
          return AuthResult(success: false, message: 'Suppression annulee.');
        }
        await account.reauthenticateWithCredential(credential);
      }
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _reauthErrorMessage(e));
    } catch (_) {
      return AuthResult(success: false, message: 'Suppression impossible.');
    }
    final drafts = StudentDraftStore.instance;
    _deletingAccount = true;
    try {
      await AdminActions.leaveOrganisation();
      final draft = await drafts.load();
      await PrivatePdfs.instance.delete(draft?.pdfPath);
      await drafts.clear();
      var loginDeleted = true;
      try {
        await account.delete();
      } catch (_) {
        loginDeleted = false;
      }
      await logout();
      return AuthResult(
        success: true,
        message: loginDeleted
            ? 'Compte supprime.'
            : 'Compte ferme. Son identifiant de connexion n\'a pas pu etre '
                  'supprime : signalez-le a votre administrateur.',
      );
    } on AdminActionException catch (e) {
      return AuthResult(success: false, message: e.message);
    } finally {
      _deletingAccount = false;
    }
  }

  Future<AuthResult> signInWithGoogle() async {
    if (!AppEnvironment.current.googleSignInAvailable) {
      return AuthResult(
        success: false,
        message: 'Connexion Google indisponible dans cet environnement.',
      );
    }
    await FirestoreCache.ready;
    try {
      final firebase_auth.UserCredential userCredential;
      if (kIsWeb) {
        // Version web : fenêtre Google ouverte par Firebase Auth, sans
        // identifiant client à configurer dans web/index.html.
        userCredential = await _auth.signInWithPopup(
          firebase_auth.GoogleAuthProvider()..addScope('email'),
        );
      } else {
        final credential = await _googleCredential();
        if (credential == null) {
          return AuthResult(
            success: false,
            message: 'Connexion Google annulee.',
          );
        }
        userCredential = await _auth.signInWithCredential(credential);
      }
      if (userCredential.user == null) {
        return AuthResult(
          success: false,
          message: 'Connexion Google impossible. Veuillez reessayer.',
        );
      }
      _pendingLog = (
        action: 'Connexion',
        details: 'Utilisateur connecte avec Google.',
      );
      return AuthResult(success: true, message: 'Connexion Google reussie.');
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _googleErrorMessage(e));
    } on PlatformException catch (e) {
      return AuthResult(
        success: false,
        message: _googlePlatformErrorMessage(e),
      );
    } catch (_) {
      return AuthResult(
        success: false,
        message: 'Connexion Google impossible. Veuillez reessayer.',
      );
    }
  }

  String _providerFromFirebaseUser(firebase_auth.User firebaseUser) {
    if (firebaseUser.providerData.isEmpty) return 'password';
    return firebaseUser.providerData.first.providerId;
  }

  static String? _realEmail(firebase_auth.User account) =>
      isTechnicalEmail(account.email) ? null : account.email;

  User _userFromFirestore(String uid, String orgId, Map<String, dynamic> data) {
    return User(
      id: uid,
      username: (data['username'] as String?) ?? 'Utilisateur',
      role: (data['role'] as String?) ?? '',
      status: (data['status'] as String?) ?? '',
      createdAt: _readCreatedAt(data['createdAt']),
      orgId: orgId,
    );
  }

  DateTime _readCreatedAt(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value) ?? DateTime.now();
    return DateTime.now();
  }

  String _loginErrorMessage(firebase_auth.FirebaseAuthException e) {
    switch (e.code) {
      case 'user-not-found':
        return 'Utilisateur introuvable.';
      case 'wrong-password':
      case 'invalid-credential':
        return "Nom d'utilisateur ou mot de passe incorrect.";
      case 'too-many-requests':
        return 'Trop de tentatives. Veuillez reessayer plus tard.';
      case 'invalid-email':
        return "Nom d'utilisateur invalide.";
      case 'operation-not-allowed':
        return "L'authentification par email/mot de passe n'est pas active dans Firebase.";
      case 'user-disabled':
        return 'Ce compte a ete desactive.';
      case 'network-request-failed':
        return 'Connexion internet requise. Verifiez le reseau et reessayez.';
      default:
        return 'Connexion impossible. Veuillez reessayer.';
    }
  }

  String _registerErrorMessage(
    firebase_auth.FirebaseAuthException e, {
    required bool withEmail,
  }) {
    switch (e.code) {
      case 'email-already-in-use':
        return withEmail
            ? 'Un compte existe deja avec cette adresse : connectez-vous, puis '
                  'saisissez votre code.'
            : "Nom d'utilisateur deja pris dans cette organisation.";
      case 'invalid-email':
        return "Nom d'utilisateur invalide.";
      case 'weak-password':
        return 'Le mot de passe est trop faible.';
      case 'network-request-failed':
        return 'Connexion internet requise. Verifiez le reseau et reessayez.';
      default:
        return 'Creation du compte impossible. Veuillez reessayer.';
    }
  }

  String _googleErrorMessage(firebase_auth.FirebaseAuthException e) {
    switch (e.code) {
      case 'account-exists-with-different-credential':
        return 'Un compte existe deja avec cette adresse email.';
      case 'network-request-failed':
        return 'Connexion internet requise. Verifiez le reseau et reessayez.';
      case 'popup-closed-by-user':
      case 'canceled':
        return 'Connexion Google annulee.';
      default:
        return 'Connexion Google impossible. Veuillez reessayer.';
    }
  }

  String _profileReadErrorMessage(FirebaseException e) => switch (e.code) {
    'permission-denied' => 'Acces refuse a votre organisation.',
    'unavailable' => 'Connexion internet requise.',
    _ => 'Votre compte est impossible a charger. Reessayez.',
  };

  String _googlePlatformErrorMessage(PlatformException e) {
    final rawMessage = '${e.code} ${e.message ?? ''} ${e.details ?? ''}';
    if (rawMessage.contains('10') || e.code == 'sign_in_failed') {
      return "Connexion Google non configuree pour Android. Ajoutez les empreintes SHA-1/SHA-256 de cette version dans le projet Firebase.";
    }
    if (e.code == 'sign_in_canceled') {
      return 'Connexion Google annulee.';
    }

    return 'Connexion Google impossible. Verifiez la configuration Google Sign-In.';
  }
}
