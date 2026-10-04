// Cycle de vie du lot côté client : transitions, rôles, hors ligne
// (appels Cloud Functions simulés, données fictives).
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/batch_state.dart';
import 'package:card_manager/core/services/card_identifier.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:card_manager/core/services/student_batch.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

User _user(String role) => User(
  id: 'uid-$role',
  username: 'compte_$role',
  passwordHash: '',
  role: role,
  status: 'active',
  createdAt: DateTime(2026),
);

String _key(String matricule) =>
    CardIdentifier.tryParse(CardIdType.matricule, matricule)!.key;

StudentBatchDraft _readyDraft() {
  final draft = StudentBatchDraft(sourcePaths: ['a.png', 'b.png', 'c.png']);
  draft.setIdentifier(0, 'ETU-0001');
  draft.setIdentifier(1, 'ETU-0002');
  draft.setIdentifier(2, 'ETU-0003');
  draft.applyHistory({
    _key('ETU-0001'): null,
    _key('ETU-0002'): PrintHistoryEntry(
      printCount: 1,
      lastPrintedAt: DateTime(2026, 9, 1),
      lastPrintedByName: 'jean_martin',
    ),
    _key('ETU-0003'): null,
  }, DateTime(2026, 10, 5));
  draft.decide(1, CardDecision.reimprimer, reason: 'Carte perdue');
  draft.decide(2, CardDecision.retirer);
  return draft;
}

void main() {
  late List<(String, Map<String, dynamic>)> calls;
  late Map<String, dynamic> Function(String, Map<String, dynamic>) responder;
  late BatchService service;

  setUp(() {
    calls = [];
    responder = (_, _) => {'batchId': 'lot-1', 'ok': true};
    service = BatchService.withCaller((name, data) async {
      calls.add((name, data));
      return responder(name, data);
    });
    AuthService.instance.setCurrentUserForTest(_user('user'));
  });

  tearDown(() => AuthService.instance.setCurrentUserForTest(null));

  group('BatchStateMachine', () {
    const valid = {
      (BatchStatus.brouillon, BatchStatus.controle),
      (BatchStatus.brouillon, BatchStatus.annule),
      (BatchStatus.controle, BatchStatus.brouillon),
      (BatchStatus.controle, BatchStatus.pdfPrepare),
      (BatchStatus.controle, BatchStatus.annule),
      (BatchStatus.pdfPrepare, BatchStatus.enregistreLocal),
      (BatchStatus.pdfPrepare, BatchStatus.envoyeImprimerie),
      (BatchStatus.pdfPrepare, BatchStatus.annule),
      (BatchStatus.enregistreLocal, BatchStatus.impressionConfirmee),
      (BatchStatus.enregistreLocal, BatchStatus.annule),
      (BatchStatus.envoyeImprimerie, BatchStatus.impressionConfirmee),
      (BatchStatus.envoyeImprimerie, BatchStatus.annule),
    };

    test('exactement le tableau des transitions valides', () {
      for (final from in BatchStatus.values) {
        for (final to in BatchStatus.values) {
          expect(
            BatchStateMachine.canTransition(from, to),
            valid.contains((from, to)),
            reason: '${from.value} -> ${to.value}',
          );
        }
      }
    });

    test('valeurs identiques au serveur (functions/batch_state.js)', () {
      expect(BatchStatus.values.map((s) => s.value), [
        'brouillon',
        'controle',
        'pdf_prepare',
        'enregistre_local',
        'envoye_imprimerie',
        'impression_confirmee',
        'annule',
      ]);
    });
  });

  group('BatchService', () {
    test('soumission : decisions et motifs envoyes au serveur', () async {
      final batchId = await service.submit(_readyDraft());
      expect(batchId, 'lot-1');
      final (name, data) = calls.single;
      expect(name, 'submitBatch');
      expect(data.containsKey('batchId'), isFalse);
      expect(data['items'], [
        {
          'idType': 'matricule',
          'value': 'ETU-0001',
          'decision': 'new',
          'reason': '',
        },
        {
          'idType': 'matricule',
          'value': 'ETU-0002',
          'decision': 'reprint',
          'reason': 'Carte perdue',
        },
        {
          'idType': 'matricule',
          'value': 'ETU-0003',
          'decision': 'removed',
          'reason': '',
        },
      ]);
    });

    test(
      'carte deja imprimee sans decision : refus avant tout appel',
      () async {
        final draft = _readyDraft();
        draft.decide(1, CardDecision.aucune);
        await expectLater(
          service.submit(draft),
          throwsA(isA<BatchException>()),
        );
        expect(calls, isEmpty);
      },
    );

    test('transition invalide refusee localement, sans appel', () async {
      for (final (from, to) in [
        (BatchStatus.controle, BatchStatus.envoyeImprimerie),
        (BatchStatus.annule, BatchStatus.brouillon),
        (BatchStatus.impressionConfirmee, BatchStatus.annule),
      ]) {
        await expectLater(
          service.transition('lot-1', from, to),
          throwsA(isA<BatchException>()),
          reason: '${from.value} -> ${to.value}',
        );
      }
      await expectLater(
        service.confirm('lot-1', BatchStatus.pdfPrepare),
        throwsA(isA<BatchException>()),
      );
      expect(calls, isEmpty);
    });

    test('transition valide transmise avec l\'empreinte du PDF', () async {
      await service.transition(
        'lot-1',
        BatchStatus.controle,
        BatchStatus.pdfPrepare,
        pdfSha256: 'a' * 64,
      );
      expect(calls.single.$1, 'transitionBatch');
      expect(calls.single.$2, {
        'batchId': 'lot-1',
        'to': 'pdf_prepare',
        'pdfSha256': 'a' * 64,
      });
    });

    test('hors ligne : finalisation refusee, message explicite', () async {
      responder = (_, _) => throw FirebaseFunctionsException(
        code: 'unavailable',
        message: 'offline',
      );
      for (final action in <Future<Object?> Function()>[
        () => service.submit(_readyDraft()),
        () => service.confirm('lot-1', BatchStatus.envoyeImprimerie),
        () => service.transition(
          'lot-1',
          BatchStatus.pdfPrepare,
          BatchStatus.enregistreLocal,
        ),
      ]) {
        await expectLater(
          action(),
          throwsA(
            isA<BatchException>().having(
              (e) => e.message,
              'message',
              contains('Connexion requise'),
            ),
          ),
        );
      }
    });

    test('refus serveur : cartes en conflit remontees', () async {
      responder = (_, _) => throw FirebaseFunctionsException(
        code: 'failed-precondition',
        message: "L'historique a change",
        details: {
          'conflicts': ['ETU-0001'],
        },
      );
      await expectLater(
        service.submit(_readyDraft()),
        throwsA(
          isA<BatchException>().having((e) => e.conflicts, 'conflicts', [
            'ETU-0001',
          ]),
        ),
      );
    });

    test('confirmation : conflit parallele remonte, pas de succes', () async {
      responder = (_, _) => {
        'ok': false,
        'status': 'brouillon',
        'conflicts': ['ETU-0001'],
      };
      final result = await service.confirm(
        'lot-1',
        BatchStatus.enregistreLocal,
      );
      expect(result.ok, isFalse);
      expect(result.conflicts, ['ETU-0001']);
    });

    test(
      'roles : imprimerie ne gere pas de lot, user ne duplique pas',
      () async {
        AuthService.instance.setCurrentUserForTest(_user('imprimerie'));
        await expectLater(
          service.submit(_readyDraft()),
          throwsA(isA<AccessDeniedException>()),
        );
        await service.recordDuplication(5);

        AuthService.instance.setCurrentUserForTest(_user('user'));
        await expectLater(
          service.recordDuplication(5),
          throwsA(isA<AccessDeniedException>()),
        );
        expect(calls.map((c) => c.$1), ['recordDuplication']);
      },
    );
  });
}
