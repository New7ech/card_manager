// Identifiants de compte et codes d'invitation (données fictives).
import 'dart:io';

import 'package:card_manager/core/services/account_identity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('invitation : aller-retour, saisie tolerante', () {
    final invite = InviteCode.generate('imprimerie-fictive');
    expect(InviteCode.tryParse('$invite')!.code, invite.code);
    for (final raw in [
      'org-a/ABCD-EFGH-2345',
      ' ORG-A / abcd efgh 2345 ',
      'org-a/ABCDEFGH2345',
    ]) {
      final parsed = InviteCode.tryParse(raw)!;
      expect((parsed.orgId, parsed.code), ('org-a', 'ABCDEFGH2345'));
    }
  });

  test('invitation mal formee refusee', () {
    for (final raw in [
      '',
      'ABCD-EFGH-2345',
      'org-a/ABCD',
      'org-a/ABCD-EFGH-2340', // 0 ambigu, jamais produit
      'org-a/x/ABCD-EFGH-2345',
      '../ABCD-EFGH-2345',
    ]) {
      expect(InviteCode.tryParse(raw), isNull, reason: raw);
    }
  });

  test('meme nom dans deux organisations : deux adresses techniques', () {
    final a = technicalEmail(orgId: 'org-a', username: ' Amina ');
    expect(a, 'amina@org-a.cardmanager.internal');
    expect(a, isNot(technicalEmail(orgId: 'org-b', username: 'amina')));
    expect(isTechnicalEmail(a), isTrue);
    expect(orgIdOfTechnicalEmail(a), 'org-a');
    expect(orgIdOfTechnicalEmail('amina@exemple.test'), isNull);
  });

  test('connexion par email ou par nom', () {
    expect(
      loginEmail(identifier: ' amina@exemple.test ', orgId: ''),
      'amina@exemple.test',
    );
    expect(
      loginEmail(identifier: 'Amina', orgId: ' Org-A '),
      'amina@org-a.cardmanager.internal',
    );
    expect(loginEmail(identifier: 'amina', orgId: ''), isNull);
    expect(loginEmail(identifier: 'amina@', orgId: 'org-a'), isNull);
  });

  test('noms et mots de passe', () {
    for (final ok in ['amina', 'amina.diallo', 'a_1', 'Amina-2']) {
      expect(usernameError(ok), isNull, reason: ok);
    }
    for (final bad in ['ab', '.amina', 'amina.', 'a..b', 'é' * 4, 'a b c']) {
      expect(usernameError(bad), isNotNull, reason: bad);
    }
    expect(passwordError('Abcdefg1'), isNull);
    expect(passwordError('abcdefg1'), isNotNull);
  });

  test('formats alignes sur firestore.rules', () {
    final rules = File('firestore.rules').readAsStringSync();
    for (final format in [
      r"'^[a-z0-9][a-z0-9-]{1,28}[a-z0-9]$'",
      r"'^[A-HJ-NP-Z2-9]{12}$'",
      r"'^[a-z0-9._-]{3,30}$'",
    ]) {
      expect(rules, contains(format));
    }
  });
}
