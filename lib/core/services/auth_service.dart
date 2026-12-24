import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as firebase_auth;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'app_environment.dart';
import 'database_service.dart';
import 'role_policy.dart';

String _usernameToEmail(String username) =>
    '${username.trim().toLowerCase()}@cardmanager.internal';

final RegExp _usernameRegExp = RegExp(r'^[a-zA-Z0-9._-]+$');

bool _isUsernameValid(String username) =>
    _usernameRegExp.hasMatch(username.trim());

String _usernameValidationError() =>
    "Le nom d'utilisateur ne peut contenir que des lettres, chiffres, '.', '_' ou '-'.";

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
    _profileController.add(user);
  }

  /// Réservé aux tests : injecte un profil sans passer par Firebase.
  @visibleForTesting
  void setCurrentUserForTest(User? user) => _setCurrentUser(user);

  /// Met à jour le profil courant à partir du document Firestore `users/{uid}`
  /// reçu en temps réel. Retourne l'ancien rôle si le rôle a changé.
  ({bool roleChanged, String previousRole}) applyProfileSnapshot(
    String uid,
    Map<String, dynamic> data,
  ) {
    final previous = _currentUser;
    final updated = _userFromFirestore(
      uid,
      data,
      displayName: _auth.currentUser?.displayName,
      email: _auth.currentUser?.email,
    );
    final roleChanged = previous != null && previous.role != updated.role;
    if (previous == null ||
        roleChanged ||
        previous.status != updated.status ||
        previous.username != updated.username) {
      _setCurrentUser(updated);
    }
    return (roleChanged: roleChanged, previousRole: previous?.role ?? '');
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
        final targetName = targetData['username'] ?? targetUid;
        tx.update(_usersCollection.doc(targetUid), {
          'role': newRole,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        tx.set(_firestore.collection('activity_feed').doc(), {
          'userId': actor.id,
          'username': actorData['username'] ?? actor.username,
          'action': 'Modif Role',
          'details': 'Role de $targetName change en : $newRole',
          'count': null,
          'timestamp': FieldValue.serverTimestamp(),
        });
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
      _firestore.collection('users');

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
      await _firestore.collection('activity_feed').add({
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

  Future<void> logAdminActionToFirestore(String action, String details) async {
    final firebaseUser = _auth.currentUser;
    if (firebaseUser == null) return;

    try {
      final username =
          _currentUser?.username ??
          firebaseUser.displayName ??
          firebaseUser.email?.split('@').first ??
          'Admin';

      await _firestore.collection('activity_feed').add({
        'userId': firebaseUser.uid,
        'username': username,
        'action': action,
        'details': details,
        'count': null,
        'timestamp': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // Le journal distant admin ne doit jamais bloquer l'action locale.
    }
  }

  Future<AuthResult> login(String username, String password) async {
    final trimmedUsername = username.trim();
    if (trimmedUsername.isEmpty) {
      return AuthResult(
        success: false,
        message: "Le nom d'utilisateur ne peut pas etre vide.",
      );
    }

    if (!_isUsernameValid(trimmedUsername)) {
      return AuthResult(success: false, message: _usernameValidationError());
    }

    try {
      final credential = await _auth.signInWithEmailAndPassword(
        email: _usernameToEmail(username),
        password: password,
      );
      final firebaseUser = credential.user;

      if (firebaseUser == null) {
        return AuthResult(
          success: false,
          message: 'Connexion impossible. Veuillez reessayer.',
        );
      }

      final profileResult = await _loadOrCreateUserProfile(
        firebaseUser,
        username: trimmedUsername,
        provider: 'password',
      );
      final user = profileResult.user;

      _setCurrentUser(user);
      await DatabaseService.instance.logActivity(
        user.username,
        'Connexion',
        'Utilisateur connecte avec succes.',
      );

      return AuthResult(
        success: true,
        message: 'Connexion reussie.',
        user: user,
      );
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _loginErrorMessage(e));
    } on _ProfileException catch (e) {
      await _auth.signOut().catchError((_) {});
      _setCurrentUser(null);
      return AuthResult(success: false, message: e.message);
    } catch (_) {
      return AuthResult(
        success: false,
        message: 'Connexion impossible. Veuillez reessayer.',
      );
    }
  }

  Future<AuthResult> register(String username, String password) async {
    final trimmedUsername = username.trim();
    if (trimmedUsername.isEmpty) {
      return AuthResult(
        success: false,
        message: "Le nom d'utilisateur ne peut pas etre vide.",
      );
    }

    if (!_isUsernameValid(trimmedUsername)) {
      return AuthResult(success: false, message: _usernameValidationError());
    }

    final passwordRegex = RegExp(r'^(?=.*[A-Z])(?=.*\d).{8,}$');
    if (!passwordRegex.hasMatch(password)) {
      return AuthResult(
        success: false,
        message:
            'Le mot de passe doit faire au moins 8 caracteres et contenir au moins 1 majuscule et 1 chiffre.',
      );
    }

    firebase_auth.User? firebaseUser;
    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: _usernameToEmail(trimmedUsername),
        password: password,
      );
      firebaseUser = credential.user;

      if (firebaseUser == null) {
        return AuthResult(
          success: false,
          message: 'Creation du compte impossible. Veuillez reessayer.',
        );
      }

      await firebaseUser.updateDisplayName(trimmedUsername);
      await _usersCollection.doc(firebaseUser.uid).set({
        'uid': firebaseUser.uid,
        'username': trimmedUsername,
        if (firebaseUser.email != null) 'email': firebaseUser.email,
        'status': 'active',
        'provider': 'password',
        'createdAt': FieldValue.serverTimestamp(),
        'lastLoginAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      final now = DateTime.now();
      final user = User(
        id: firebaseUser.uid,
        username: trimmedUsername,
        role: '',
        status: 'active',
        createdAt: now,
      );

      _setCurrentUser(user);
      await DatabaseService.instance.logActivity(
        user.username,
        'Inscription',
        'Nouveau compte cree et active.',
      );

      return AuthResult(
        success: true,
        message: 'Compte cree avec succes.',
        user: user,
      );
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _registerErrorMessage(e));
    } catch (e) {
      if (firebaseUser != null) {
        await firebaseUser.delete().catchError((_) {});
        await _auth.signOut().catchError((_) {});
      }
      return AuthResult(success: false, message: _profileWriteErrorMessage(e));
    }
  }

  Future<AuthResult> signInWithGoogle() async {
    if (!AppEnvironment.current.googleSignInAvailable) {
      return AuthResult(
        success: false,
        message: 'Connexion Google indisponible dans cet environnement.',
      );
    }
    try {
      final firebase_auth.UserCredential userCredential;
      GoogleSignInAccount? googleUser;
      if (kIsWeb) {
        // Version web : fenêtre Google ouverte par Firebase Auth, sans
        // identifiant client à configurer dans web/index.html.
        userCredential = await _auth.signInWithPopup(
          firebase_auth.GoogleAuthProvider()..addScope('email'),
        );
      } else {
        googleUser = await _googleSignIn.signIn();
        if (googleUser == null) {
          return AuthResult(
            success: false,
            message: 'Connexion Google annulee.',
          );
        }

        final googleAuth = await googleUser.authentication;
        final credential = firebase_auth.GoogleAuthProvider.credential(
          accessToken: googleAuth.accessToken,
          idToken: googleAuth.idToken,
        );
        userCredential = await _auth.signInWithCredential(credential);
      }
      final firebaseUser = userCredential.user;

      if (firebaseUser == null) {
        return AuthResult(
          success: false,
          message: 'Connexion Google impossible. Veuillez reessayer.',
        );
      }

      final profileResult = await _loadOrCreateUserProfile(
        firebaseUser,
        username: _googleUsername(firebaseUser, googleUser),
        provider: 'google.com',
      );
      final user = profileResult.user;

      _setCurrentUser(user);
      await DatabaseService.instance.logActivity(
        user.username,
        profileResult.created ? 'Inscription' : 'Connexion',
        profileResult.created
            ? 'Nouveau compte Google cree et active.'
            : 'Utilisateur connecte avec Google.',
      );
      // Nouveau compte sans rôle : visible des admins (onglet Utilisateurs).

      return AuthResult(
        success: true,
        message: 'Connexion Google reussie.',
        user: user,
      );
    } on firebase_auth.FirebaseAuthException catch (e) {
      return AuthResult(success: false, message: _googleErrorMessage(e));
    } on _ProfileException catch (e) {
      await _auth.signOut().catchError((_) {});
      if (!kIsWeb) await _googleSignIn.signOut().catchError((_) => null);
      _setCurrentUser(null);
      return AuthResult(success: false, message: e.message);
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

  Future<AuthResult> changePassword(
    String username,
    String oldPassword,
    String newPassword,
  ) async {
    final firebaseUser = _auth.currentUser;
    if (firebaseUser == null) {
      return AuthResult(success: false, message: 'Aucune session active.');
    }

    final passwordRegex = RegExp(r'^(?=.*[A-Z])(?=.*\d).{8,}$');
    if (!passwordRegex.hasMatch(newPassword)) {
      return AuthResult(
        success: false,
        message:
            'Le nouveau mot de passe doit faire au moins 8 caracteres et contenir au moins 1 majuscule et 1 chiffre.',
      );
    }

    try {
      final credential = firebase_auth.EmailAuthProvider.credential(
        email: _usernameToEmail(username),
        password: oldPassword,
      );
      await firebaseUser.reauthenticateWithCredential(credential);
      await firebaseUser.updatePassword(newPassword);

      await DatabaseService.instance.logActivity(
        username,
        'Changement MDP',
        'Mot de passe modifie avec succes.',
      );

      return AuthResult(
        success: true,
        message: 'Mot de passe modifie avec succes.',
        user: _currentUser,
      );
    } on firebase_auth.FirebaseAuthException catch (e) {
      if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
        return AuthResult(
          success: false,
          message: 'Ancien mot de passe incorrect.',
        );
      }
      return AuthResult(
        success: false,
        message: 'Modification du mot de passe impossible.',
      );
    } catch (_) {
      return AuthResult(
        success: false,
        message: 'Modification du mot de passe impossible.',
      );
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
    _setCurrentUser(null);
    await _auth.signOut();
    if (!kIsWeb) await _googleSignIn.signOut();
  }

  Future<User?> checkSession() async {
    final firebaseUser =
        _auth.currentUser ?? await _auth.authStateChanges().first;

    if (firebaseUser == null) {
      _setCurrentUser(null);
      return null;
    }

    final profileResult = await _loadOrCreateUserProfile(firebaseUser);
    final user = profileResult.user;

    _setCurrentUser(user);
    return user;
  }

  Future<_ProfileLoadResult> _loadOrCreateUserProfile(
    firebase_auth.User firebaseUser, {
    String? username,
    String? provider,
  }) async {
    final doc = _usersCollection.doc(firebaseUser.uid);
    try {
      final snapshot = await doc.get();

      if (snapshot.exists) {
        await _refreshExistingUserProfile(
          doc,
          firebaseUser,
          provider: provider,
        );
        return _ProfileLoadResult(
          user: _userFromFirestore(
            firebaseUser.uid,
            snapshot.data() ?? {},
            displayName: firebaseUser.displayName,
            email: firebaseUser.email,
          ),
          created: false,
        );
      }

      final profileUsername = _profileUsername(
        firebaseUser,
        fallbackUsername: username,
      );
      final profileData = <String, dynamic>{
        'uid': firebaseUser.uid,
        'username': profileUsername,
        if (firebaseUser.email != null) 'email': firebaseUser.email,
        'status': 'active',
        'provider': provider ?? _providerFromFirebaseUser(firebaseUser),
        'createdAt': FieldValue.serverTimestamp(),
        'lastLoginAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      };
      await doc.set(profileData);

      return _ProfileLoadResult(
        user: User(
          id: firebaseUser.uid,
          username: profileUsername,
          role: '',
          status: 'active',
          createdAt: DateTime.now(),
        ),
        created: true,
      );
    } on FirebaseException catch (e) {
      throw _ProfileException(_profileReadWriteErrorMessage(e));
    }
  }

  Future<void> _refreshExistingUserProfile(
    DocumentReference<Map<String, dynamic>> doc,
    firebase_auth.User firebaseUser, {
    String? provider,
  }) async {
    try {
      await doc.set({
        if (firebaseUser.email != null) 'email': firebaseUser.email,
        'provider': provider ?? _providerFromFirebaseUser(firebaseUser),
        'lastLoginAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {
      // La mise a jour du profil ne doit pas bloquer une session Firebase valide.
    }
  }

  String _providerFromFirebaseUser(firebase_auth.User firebaseUser) {
    if (firebaseUser.providerData.isEmpty) return 'password';
    return firebaseUser.providerData.first.providerId;
  }

  String _googleUsername(
    firebase_auth.User firebaseUser,
    GoogleSignInAccount? googleUser,
  ) {
    final displayName = firebaseUser.displayName ?? googleUser?.displayName;
    if (displayName != null && displayName.trim().isNotEmpty) {
      return displayName.trim();
    }

    final email = firebaseUser.email ?? googleUser?.email ?? '';
    return email.split('@').first;
  }

  String _profileUsername(
    firebase_auth.User firebaseUser, {
    String? fallbackUsername,
  }) {
    final candidates = [
      fallbackUsername,
      firebaseUser.displayName,
      firebaseUser.email?.split('@').first,
    ];

    for (final candidate in candidates) {
      final value = candidate?.trim();
      if (value != null && value.isNotEmpty) return value;
    }

    return 'Utilisateur';
  }

  User _userFromFirestore(
    String uid,
    Map<String, dynamic> data, {
    String? displayName,
    String? email,
  }) {
    final username =
        (data['username'] as String?) ??
        displayName ??
        (email == null ? 'Utilisateur' : email.split('@').first);

    return User(
      id: uid,
      username: username,
      role: (data['role'] as String?) ?? '',
      status: (data['status'] as String?) ?? '',
      createdAt: _readCreatedAt(data['createdAt']),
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

  String _registerErrorMessage(firebase_auth.FirebaseAuthException e) {
    switch (e.code) {
      case 'email-already-in-use':
        return "Nom d'utilisateur deja pris.";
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

  String _profileWriteErrorMessage(Object error) {
    if (error is FirebaseException) {
      return _profileReadWriteErrorMessage(error);
    }

    return 'Creation du compte impossible. Veuillez reessayer.';
  }

  String _profileReadWriteErrorMessage(FirebaseException e) {
    switch (e.code) {
      case 'permission-denied':
        return "Acces Firestore refuse. Publiez les regles Firestore du projet et verifiez que le document users/{uid} est lisible par son proprietaire.";
      case 'unavailable':
        return 'Firestore est indisponible. Verifiez la connexion internet et reessayez.';
      case 'not-found':
        return 'La base Firestore du projet Firebase est introuvable ou non initialisee.';
      default:
        return 'Profil Firebase impossible a charger. Verifiez la configuration Firestore.';
    }
  }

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

class _ProfileLoadResult {
  final User user;
  final bool created;

  const _ProfileLoadResult({required this.user, required this.created});
}
