// Les chemins Firestore ne sont écrits qu'à un seul endroit : aucun écran ne
// peut lire une collection hors de son organisation.
import 'dart:io';

import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/org_paths.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('aucun chemin Firestore hors de org_paths.dart', () {
    final path = RegExp(
      r'\.\s*collection(Group)?\s*\('
      r'|(instance|_db|_firestore|db)\s*\.\s*doc\s*\(',
    );
    final found = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            path.hasMatch(f.readAsStringSync()))
          f.path.replaceAll(r'\', '/'),
    ];
    expect(found, ['lib/core/services/org_paths.dart']);
  });

  test('l\'organisation suit la session', () {
    addTearDown(() => AuthService.instance.setCurrentUserForTest(null));
    User user(String orgId) => User(
      id: 'uid',
      username: 'compte_fictif',
      role: 'admin',
      status: 'active',
      createdAt: DateTime(2026),
      orgId: orgId,
    );
    expect(() => OrgPaths.current, throwsStateError);
    AuthService.instance.setCurrentUserForTest(user('org-a'));
    expect(OrgPaths.current.orgId, 'org-a');
    AuthService.instance.setCurrentUserForTest(user('org-b'));
    expect(OrgPaths.current.orgId, 'org-b');
    AuthService.instance.setCurrentUserForTest(null);
    expect(() => OrgPaths.current, throwsStateError);
  });
}
