// Rapports côté client, mention de transparence et suppression du token
// Telegram stocké par les anciennes versions (données fictives).
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:card_manager/core/services/telegram_service.dart';
import 'package:card_manager/screens/home_screen.dart';
import 'package:card_manager/screens/traceability_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

User _user(String role) => User(
  id: 'uid-$role',
  username: 'compte_$role',
  passwordHash: '',
  role: role,
  status: 'active',
  createdAt: DateTime(2026),
);

void main() {
  tearDown(() => AuthService.instance.setCurrentUserForTest(null));

  group('BatchService.sendReport', () {
    late List<Map<String, dynamic>> calls;
    late String status;
    late BatchService service;

    setUp(() {
      calls = [];
      status = 'sent';
      service = BatchService.withCaller((name, data) async {
        expect(name, 'sendReport');
        calls.add(data);
        return {'status': status, 'sent': 1, 'failed': 0};
      });
    });

    test(
      'rapport final envoye par l\'operateur, une seule operation',
      () async {
        AuthService.instance.setCurrentUserForTest(_user('user'));
        expect(await service.sendReport('lot-1'), 'Rapport envoye.');
        expect(calls.single, {'batchId': 'lot-1', 'kind': 'final'});
      },
    );

    test('nouvel envoi : le serveur signale l\'absence de doublon', () async {
      AuthService.instance.setCurrentUserForTest(_user('user'));
      status = 'already_sent';
      expect(await service.sendReport('lot-1'), contains('aucun doublon'));
    });

    test('echec : message explicite (journalise cote serveur)', () async {
      AuthService.instance.setCurrentUserForTest(_user('user'));
      status = 'failed';
      expect(await service.sendReport('lot-1'), contains('journalise'));
    });

    test('nouvelle tentative de l\'audit : admin uniquement', () async {
      AuthService.instance.setCurrentUserForTest(_user('user'));
      await expectLater(
        service.sendReport('lot-1', kind: 'audit'),
        throwsA(isA<AccessDeniedException>()),
      );
      AuthService.instance.setCurrentUserForTest(_user('imprimerie'));
      await expectLater(
        service.sendReport('lot-1'),
        throwsA(isA<AccessDeniedException>()),
      );
      AuthService.instance.setCurrentUserForTest(_user('admin'));
      await service.sendReport('lot-1', kind: 'audit');
      expect(calls.single['kind'], 'audit');
    });
  });

  test('token Telegram des anciennes versions efface de l\'appareil', () async {
    FlutterSecureStorage.setMockInitialValues({
      'telegram_bot_token': '000000:token-fictif',
      'telegram_chat_id': '-1001',
      'autre_cle': 'conservee',
    });
    await TelegramService.instance.purgeLegacyLocalConfig();
    const storage = FlutterSecureStorage();
    expect(await storage.read(key: 'telegram_bot_token'), isNull);
    expect(await storage.read(key: 'telegram_chat_id'), isNull);
    expect(await storage.read(key: 'autre_cle'), 'conservee');
  });

  for (final role in ['admin', 'imprimerie', 'user', '']) {
    testWidgets('mention de tracabilite accessible (role "$role")', (
      tester,
    ) async {
      AuthService.instance.setCurrentUserForTest(_user(role));
      await tester.pumpWidget(const MaterialApp(home: MainMenuScreen()));
      await tester.pump();
      // Aucune fenêtre n'est imposée pendant le travail...
      expect(find.text(traceabilityNotice), findsNothing);
      // ... mais la mention est consultable depuis le menu.
      await tester.tap(find.byTooltip('Tracabilite'));
      await tester.pumpAndSettle();
      expect(find.text(traceabilityNotice), findsOneWidget);
    });
  }
}
