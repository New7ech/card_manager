import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:flutter_test/flutter_test.dart';

User _user(String role, {String status = 'active', String id = 'uid-test'}) =>
    User(
      id: id,
      username: 'compte_fictif',
      role: role,
      status: status,
      createdAt: DateTime(2026),
    );

void main() {
  group('RolePolicy.can : matrice des droits', () {
    const expected = {
      'admin': {
        AppAction.classerCarteEtudiant,
        AppAction.classerCarteVisite,
        AppAction.scannerPdf,
        AppAction.maintenance,
        AppAction.administration,
      },
      'imprimerie': {AppAction.classerCarteVisite},
      'user': {AppAction.classerCarteEtudiant, AppAction.scannerPdf},
    };

    expected.forEach((role, allowed) {
      for (final action in AppAction.values) {
        test('$role / ${action.name}', () {
          expect(RolePolicy.can(role, action), allowed.contains(action));
        });
      }
    });

    test('role absent, vide ou inconnu : aucun acces', () {
      for (final role in [null, '', 'Admin', 'superadmin', 'USER']) {
        for (final action in AppAction.values) {
          expect(RolePolicy.can(role, action), isFalse, reason: '$role');
        }
      }
    });

    test('require leve un message clair si aucun role', () {
      expect(
        () => RolePolicy.require(null, AppAction.classerCarteEtudiant),
        throwsA(
          isA<AccessDeniedException>().having(
            (e) => e.message,
            'message',
            RolePolicy.noRoleMessage,
          ),
        ),
      );
    });
  });

  group('AuthService.requirePermission : garde des methodes metier', () {
    tearDown(() => AuthService.instance.setCurrentUserForTest(null));

    test('user : etudiant oui, visite/maintenance/admin non', () {
      AuthService.instance.setCurrentUserForTest(_user('user'));
      AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
      AuthService.instance.requirePermission(AppAction.scannerPdf);
      for (final action in [
        AppAction.classerCarteVisite,
        AppAction.maintenance,
        AppAction.administration,
      ]) {
        expect(
          () => AuthService.instance.requirePermission(action),
          throwsA(isA<AccessDeniedException>()),
        );
      }
    });

    test('imprimerie : visite oui, le reste non', () {
      AuthService.instance.setCurrentUserForTest(_user('imprimerie'));
      AuthService.instance.requirePermission(AppAction.classerCarteVisite);
      for (final action in [
        AppAction.classerCarteEtudiant,
        AppAction.scannerPdf,
        AppAction.maintenance,
        AppAction.administration,
      ]) {
        expect(
          () => AuthService.instance.requirePermission(action),
          throwsA(isA<AccessDeniedException>()),
        );
      }
    });

    test('admin : tout', () {
      AuthService.instance.setCurrentUserForTest(_user('admin'));
      for (final action in AppAction.values) {
        AuthService.instance.requirePermission(action);
      }
    });

    test('sans session, compte bloque ou sans role : refus', () {
      for (final user in [null, _user('admin', status: 'blocked'), _user('')]) {
        AuthService.instance.setCurrentUserForTest(user);
        expect(
          () => AuthService.instance.requirePermission(
            AppAction.classerCarteEtudiant,
          ),
          throwsA(isA<AccessDeniedException>()),
        );
      }
    });
  });

  group('RolePolicy.validateRoleChange', () {
    String? check({
      String? actorRole = 'admin',
      String actorUid = 'admin-1',
      String targetUid = 'cible',
      String? currentTargetRole = 'user',
      String newRole = 'imprimerie',
      int activeAdminCount = 2,
    }) => RolePolicy.validateRoleChange(
      actorRole: actorRole,
      actorUid: actorUid,
      targetUid: targetUid,
      currentTargetRole: currentTargetRole,
      newRole: newRole,
      activeAdminCount: activeAdminCount,
    );

    test('changement valide par un admin', () {
      expect(check(), isNull);
      expect(check(currentTargetRole: ''), isNull);
    });

    test('seul un admin peut changer un role', () {
      expect(check(actorRole: 'user'), isNotNull);
      expect(check(actorRole: 'imprimerie'), isNotNull);
      expect(check(actorRole: null), isNotNull);
    });

    test('pas de modification de son propre role', () {
      expect(check(targetUid: 'admin-1'), contains('propre role'));
    });

    test('role inconnu refuse', () {
      expect(check(newRole: 'superadmin'), contains('Role inconnu'));
    });

    test('dernier administrateur protege', () {
      expect(
        check(currentTargetRole: 'admin', newRole: 'user', activeAdminCount: 1),
        contains('dernier administrateur'),
      );
      expect(
        check(currentTargetRole: 'admin', newRole: 'user', activeAdminCount: 2),
        isNull,
      );
    });
  });
}
