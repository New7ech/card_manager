// Cycle de vie du lot côté client (formule gratuite, sans serveur) :
// transitions, confirmation par paquets, conflits, rôles, hors ligne.
// Stockage simulé en mémoire, données fictives.
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/batch_state.dart';
import 'package:card_manager/core/services/card_identifier.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:card_manager/core/services/student_batch.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_batch_backend.dart';

User _user(String role) => User(
  id: 'uid-$role',
  username: 'compte_$role',
  role: role,
  status: 'active',
  createdAt: DateTime(2026),
);

String _key(String matricule) =>
    CardIdentifier.tryParse(CardIdType.matricule, matricule)!.key;

/// Lot vérifié : [printed] = matricules déjà imprimés (décision reprint ou
/// retirer selon [reprint]), les autres inédits.
StudentBatchDraft _draft(
  List<String> values, {
  Set<String> printed = const {},
  bool reprint = true,
}) {
  final draft = StudentBatchDraft(
    sourcePaths: [for (var i = 0; i < values.length; i++) 'carte_$i.png'],
  );
  for (var i = 0; i < values.length; i++) {
    draft.setIdentifier(i, values[i]);
  }
  draft.applyHistory({
    for (final v in values)
      _key(v): printed.contains(v)
          ? PrintHistoryEntry(
              printCount: 1,
              lastPrintedAt: DateTime(2026, 9, 1),
              lastPrintedByName: 'jean_martin',
            )
          : null,
  }, DateTime(2026, 10, 5));
  for (var i = 0; i < values.length; i++) {
    if (printed.contains(values[i])) {
      reprint
          ? draft.decide(i, CardDecision.reimprimer, reason: 'Carte perdue')
          : draft.decide(i, CardDecision.retirer);
    }
  }
  return draft;
}

List<String> _values(int n) => [
  for (var i = 0; i < n; i++) 'ETU-${(i + 1).toString().padLeft(4, '0')}',
];

void main() {
  late MemoryBatchBackend backend;
  late BatchService service;

  setUp(() {
    backend = MemoryBatchBackend();
    service = BatchService(backend);
    AuthService.instance.setCurrentUserForTest(_user('user'));
  });

  tearDown(() => AuthService.instance.setCurrentUserForTest(null));

  Future<String> readyLot(StudentBatchDraft draft) async {
    final id = await service.submit(draft);
    await service.transition(
      id,
      BatchStatus.controle,
      BatchStatus.pdfPrepare,
      pdfSha256: 'a' * 64,
    );
    await service.recordExport(id, channel: 'partage');
    await service.transition(
      id,
      BatchStatus.pdfPrepare,
      BatchStatus.envoyeImprimerie,
    );
    return id;
  }

  group('BatchStateMachine', () {
    final valid = {
      (BatchStatus.brouillon, BatchStatus.controle),
      (BatchStatus.brouillon, BatchStatus.annule),
      (BatchStatus.controle, BatchStatus.brouillon),
      (BatchStatus.controle, BatchStatus.pdfPrepare),
      (BatchStatus.controle, BatchStatus.annule),
      (BatchStatus.pdfPrepare, BatchStatus.enregistreLocal),
      (BatchStatus.pdfPrepare, BatchStatus.envoyeImprimerie),
      (BatchStatus.pdfPrepare, BatchStatus.annule),
      for (final s in [
        BatchStatus.enregistreLocal,
        BatchStatus.envoyeImprimerie,
      ]) ...{
        (s, BatchStatus.confirmationEnCours),
        (s, BatchStatus.impressionConfirmee),
        (s, BatchStatus.brouillon),
        (s, BatchStatus.annule),
      },
      (BatchStatus.confirmationEnCours, BatchStatus.impressionConfirmee),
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

    test('une confirmation commencee ne peut plus etre annulee', () {
      expect(
        BatchStateMachine.canTransition(
          BatchStatus.confirmationEnCours,
          BatchStatus.annule,
        ),
        isFalse,
      );
    });
  });

  group('validation', () {
    test('contenu du lot conforme aux regles (cles, motifs, compteurs)', () {
      final content = BatchService.batchContent(
        _draft(['ETU-0001', 'ETU-0002', 'ETU-0003'], printed: {'ETU-0002'}),
      );
      expect(content['itemKeys'], [
        _key('ETU-0001'),
        _key('ETU-0002'),
        _key('ETU-0003'),
      ]);
      expect(content['reasons'], {_key('ETU-0002'): 'Carte perdue'});
      expect(content['cardCount'], 3);
      expect(content['reprintCount'], 1);
      expect(content['removedCount'], 0);
    });

    test('carte retiree : hors des cles a imprimer', () {
      final content = BatchService.batchContent(
        _draft(['ETU-0001', 'ETU-0002'], printed: {'ETU-0002'}, reprint: false),
      );
      expect(content['itemKeys'], [_key('ETU-0001')]);
      expect(content['removedCount'], 1);
    });

    test(
      'carte deja imprimee sans decision : refus avant tout appel',
      () async {
        final draft = _draft(['ETU-0001'], printed: {'ETU-0001'});
        draft.decide(0, CardDecision.aucune);
        await expectLater(
          service.submit(draft),
          throwsA(isA<BatchException>()),
        );
        expect(backend.calls, isEmpty);
      },
    );

    test('identifiant propose reutilise : une seule creation', () async {
      final id = await service.submit(_draft(['ETU-0001']), batchId: 'A' * 20);
      expect(id, 'A' * 20);
      expect(backend.batches.keys, ['A' * 20]);
    });
  });

  group('transitions', () {
    test('transition invalide refusee localement, sans appel', () async {
      for (final (from, to) in [
        (BatchStatus.controle, BatchStatus.envoyeImprimerie),
        (BatchStatus.annule, BatchStatus.brouillon),
        (BatchStatus.confirmationEnCours, BatchStatus.annule),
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
      expect(backend.calls, isEmpty);
    });

    test('hors ligne : finalisation refusee, lot inchange', () async {
      final id = await readyLot(_draft(['ETU-0001']));
      backend.offline = true;
      for (final action in <Future<Object?> Function()>[
        () => service.submit(_draft(['ETU-0009'])),
        () => service.confirm(id, BatchStatus.envoyeImprimerie),
        () => service.transition(
          id,
          BatchStatus.envoyeImprimerie,
          BatchStatus.annule,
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
      expect(backend.batches[id]!['status'], 'envoye_imprimerie');
      expect(backend.cards, isEmpty);
    });
  });

  group('confirmation', () {
    test('lot de 8 cartes : 2 paquets, rapport d\'audit, flux', () async {
      final id = await readyLot(_draft(_values(8)));
      final result = await service.confirm(id, BatchStatus.envoyeImprimerie);
      expect(result.ok, isTrue);
      expect(result.printed, 8);
      expect(result.status, BatchStatus.impressionConfirmee);
      expect(backend.calls.where((c) => c == 'confirmChunk'), hasLength(2));
      expect(backend.reports, contains('${id}_audit'));
      expect(backend.calls, contains('logImpression:8'));
      expect(backend.cards.values.every((n) => n == 1), isTrue);
    });

    test('reimpression avec motif : comptee', () async {
      backend.cards[_key('ETU-0002')] = 1;
      final id = await readyLot(
        _draft(['ETU-0001', 'ETU-0002'], printed: {'ETU-0002'}),
      );
      final result = await service.confirm(id, BatchStatus.envoyeImprimerie);
      expect(result.reprints, 1);
      expect(backend.cards[_key('ETU-0002')], 2);
    });

    test('conflit avant toute confirmation : retour en brouillon', () async {
      final id = await readyLot(_draft(['ETU-0001', 'ETU-0002']));
      backend.cards[_key('ETU-0002')] = 1; // imprimée entre-temps
      final result = await service.confirm(id, BatchStatus.envoyeImprimerie);
      expect(result.ok, isFalse);
      expect(result.status, BatchStatus.brouillon);
      expect(result.conflicts, [_key('ETU-0002')]);
      expect(backend.batches[id]!['status'], 'brouillon');
      expect(backend.cards[_key('ETU-0001')], isNull);
    });

    test('conflit en cours de confirmation : motif puis reprise', () async {
      final values = _values(8);
      final id = await readyLot(_draft(values));
      backend.cards[_key(values[7])] = 1; // dans le 2e paquet
      final first = await service.confirm(id, BatchStatus.envoyeImprimerie);
      expect(first.ok, isFalse);
      expect(first.status, BatchStatus.confirmationEnCours);
      expect(first.conflicts, [_key(values[7])]);
      expect(first.printed, 6);

      await expectLater(
        service.resolveConflicts(id, {_key(values[7]): '  '}),
        throwsA(isA<BatchException>()),
      );
      await service.resolveConflicts(id, {_key(values[7]): 'Carte abimee'});
      final second = await service.confirm(id, BatchStatus.confirmationEnCours);
      expect(second.ok, isTrue);
      expect(second.reprints, 1);
      expect(backend.cards[_key(values[7])], 2);
    });
  });

  group('contournements fermes', () {
    Matcher refused(String text) => throwsA(
      isA<BatchException>().having((e) => e.message, 'message', contains(text)),
    );

    test('annulation apres une sortie : motif obligatoire', () async {
      final id = await readyLot(_draft(['ETU-0001']));
      Future<void> cancel(String? reason) => service.transition(
        id,
        BatchStatus.envoyeImprimerie,
        BatchStatus.annule,
        reason: reason,
      );
      await expectLater(cancel(null), refused('motif'));
      await expectLater(cancel('   '), refused('motif'));
      await cancel('Planche ratee');
      expect(backend.batches[id]!['cancelReason'], 'Planche ratee');
    });

    test('sortie du PDF hors ligne : refusee', () async {
      final id = await readyLot(_draft(['ETU-0001']));
      backend.offline = true;
      await expectLater(
        service.recordExport(id, channel: 'copie'),
        refused('Connexion requise'),
      );
      expect(backend.exports, hasLength(1));
    });

    test("carte de visite : carte d'etudiant connue ou lue refusee", () async {
      final draft = _draft(['ETU-0001'])..setFingerprint(0, 'ab' * 32);
      await service.submit(draft);
      AuthService.instance.setCurrentUserForTest(_user('imprimerie'));
      Future<void> duplicate(String fp, String reason, {bool read = false}) =>
          service.recordDuplication(
            copies: 30,
            fingerprint: fp,
            reason: reason,
            studentCardRead: read,
          );
      await expectLater(
        duplicate('AB' * 16, 'Commande'),
        refused("carte d'etudiant"),
      );
      await expectLater(
        duplicate('CD' * 16, 'Commande', read: true),
        refused("carte d'etudiant"),
      );
      await expectLater(duplicate('CD' * 16, ' '), refused('Motif'));
      expect(backend.duplications, isEmpty);
      await duplicate('CD' * 16, 'Commande');
      expect(backend.duplications, [30]);
    });

    test('approbation : une decision ne vaut que pour son motif', () async {
      backend.approvalRequired = true;
      final id = await service.submit(
        _draft(['ETU-0001', 'ETU-0002'], printed: {'ETU-0002'}),
      );
      final key = _key('ETU-0002');
      expect((await service.fetchApproval(id)).pending, [key]);
      final batch = backend.batches[id]!;
      batch['refusals'] = {
        key: {'reason': 'Carte perdue', 'note': 'Deja remise'},
      };
      expect((await service.fetchApproval(id)).refused, {key: 'Deja remise'});
      batch
        ..['refusals'] = <String, dynamic>{}
        ..['approvals'] = {key: 'Carte perdue'};
      expect((await service.fetchApproval(id)).isBlocked, isFalse);
      batch['reasons'] = {key: 'Autre motif'};
      expect((await service.fetchApproval(id)).pending, [key]);
      backend.approvalRequired = false;
      expect((await service.fetchApproval(id)).isBlocked, isFalse);
    });
  });

  group('roles et rapports', () {
    test(
      'imprimerie : pas de lot etudiant ; user : pas de duplication',
      () async {
        AuthService.instance.setCurrentUserForTest(_user('imprimerie'));
        await expectLater(
          service.submit(_draft(['ETU-0001'])),
          throwsA(isA<AccessDeniedException>()),
        );
        Future<void> duplicate() => service.recordDuplication(
          copies: 5,
          fingerprint: 'AB' * 16,
          reason: 'Commande client',
        );
        await duplicate();
        AuthService.instance.setCurrentUserForTest(_user('user'));
        await expectLater(duplicate(), throwsA(isA<AccessDeniedException>()));
        expect(backend.duplications, [5]);
      },
    );

    test('admin : confirme et annule le lot d\'un operateur', () async {
      final id = await readyLot(_draft(['ETU-0001']));
      final other = await readyLot(_draft(['ETU-0002']));
      AuthService.instance.setCurrentUserForTest(_user('admin'));
      expect(
        (await service.confirm(id, BatchStatus.envoyeImprimerie)).ok,
        isTrue,
      );
      await service.transition(
        other,
        BatchStatus.envoyeImprimerie,
        BatchStatus.annule,
        reason: 'Planche ratee',
      );
      expect(backend.batches[other]!['status'], 'annule');
    });

    test('rapport final : une seule publication, sans doublon', () async {
      final id = await readyLot(_draft(['ETU-0001']));
      await service.confirm(id, BatchStatus.envoyeImprimerie);
      expect(await service.sendReport(id), 'Rapport envoye.');
      expect(await service.sendReport(id), 'Rapport deja envoye.');
    });
  });
}
