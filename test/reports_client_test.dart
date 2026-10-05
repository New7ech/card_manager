// Rapports côté client, mention de transparence et suppression du token
// Telegram stocké par les anciennes versions (données fictives).
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/report_text.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:card_manager/core/services/telegram_service.dart';
import 'package:card_manager/screens/home_screen.dart';
import 'package:card_manager/screens/traceability_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_batch_backend.dart';

User _user(String role) => User(
  id: 'uid-$role',
  username: 'compte_$role',
  role: role,
  status: 'active',
  createdAt: DateTime(2026),
);

void main() {
  tearDown(() => AuthService.instance.setCurrentUserForTest(null));

  group('rapports internes', () {
    late MemoryBatchBackend backend;
    late BatchService service;

    setUp(() {
      backend = MemoryBatchBackend()
        ..batches['lot-1'] = {'status': 'impression_confirmee'};
      service = BatchService(backend);
    });

    test("rapport final publie par l'operateur, une seule fois", () async {
      AuthService.instance.setCurrentUserForTest(_user('user'));
      expect(await service.sendReport('lot-1'), contains('transmis'));
      expect(await service.sendReport('lot-1'), contains('aucun doublon'));
      expect(backend.reports, {'lot-1_final'});
    });

    test('hors ligne : refus explicite, rien de publie', () async {
      AuthService.instance.setCurrentUserForTest(_user('user'));
      backend.offline = true;
      await expectLater(
        service.sendReport('lot-1'),
        throwsA(
          isA<BatchException>().having(
            (e) => e.message,
            'message',
            contains('Connexion requise'),
          ),
        ),
      );
      expect(backend.reports, isEmpty);
    });

    test('imprimerie ou sans role : aucun rapport', () async {
      for (final role in ['imprimerie', '']) {
        AuthService.instance.setCurrentUserForTest(_user(role));
        await expectLater(
          service.sendReport('lot-1'),
          throwsA(isA<AccessDeniedException>()),
        );
      }
    });

    test("texte du rapport : reimpressions et motifs, pas d'inedites", () {
      final text = buildBatchReport(
        batchId: 'lot-1',
        kind: 'audit',
        batch: {
          'ownerName': 'amina_diallo',
          'status': 'impression_confirmee',
          'removedCount': 1,
        },
        events: [
          {'value': 'ETU-0001', 'kind': 'print', 'printIndex': 1, 'reason': ''},
          {
            'value': 'ETU-0002',
            'kind': 'reprint',
            'printIndex': 3,
            'reason': 'Carte perdue',
          },
        ],
        createdAt: DateTime(2026, 10, 5, 8, 30),
        confirmedAt: DateTime(2026, 10, 5, 10, 5),
      );
      expect(text, contains('[Audit] Impression confirmee - Lot lot-1'));
      expect(text, contains('Operateur : amina_diallo'));
      expect(text, contains('Confirme le : 05/10/2026 10:05'));
      expect(text, contains('Cartes imprimees : 2 (dont 1 reimpression(s))'));
      expect(text, contains('Cartes retirees du lot : 1'));
      expect(
        text,
        contains('- ETU-0002 (impression n.3) - motif : Carte perdue'),
      );
      expect(text, isNot(contains('ETU-0001')));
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
