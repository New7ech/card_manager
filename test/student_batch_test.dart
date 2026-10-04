// Identification des cartes, lecture de l'historique et décisions de
// réimpression (données fictives, sans Firebase).
import 'package:card_manager/core/services/card_identifier.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/core/services/student_batch.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

final _deja = PrintHistoryEntry(
  printCount: 2,
  lastPrintedAt: DateTime(2026, 9, 1),
  lastPrintedByName: 'jean_martin',
);

String _key(String matricule) =>
    CardIdentifier.tryParse(CardIdType.matricule, matricule)!.key;

StudentBatchDraft _draftWith(List<String> matricules) {
  final draft = StudentBatchDraft(
    sourcePaths: [for (var i = 0; i < matricules.length; i++) 'carte_$i.png'],
  );
  for (var i = 0; i < matricules.length; i++) {
    draft.setIdentifier(i, matricules[i]);
  }
  return draft;
}

void main() {
  group('CardIdentifier', () {
    test('normalise la saisie (majuscules, sans espaces)', () {
      final id = CardIdentifier.tryParse(CardIdType.matricule, ' etu 0001 ');
      expect(id!.value, 'ETU0001');
      expect(id.key, 'matricule_ETU0001');
    });

    test('identifiant vide ou invalide refuse avec un message', () {
      for (final raw in ['', '   ', 'AB', 'ETU#01', 'é123']) {
        String? error;
        final id = CardIdentifier.tryParse(
          CardIdType.matricule,
          raw,
          onError: (m) => error = m,
        );
        expect(id, isNull, reason: raw);
        expect(error, isNotNull, reason: raw);
      }
    });

    test('la cle encode les caracteres interdits dans un id Firestore', () {
      final id = CardIdentifier.tryParse(CardIdType.matricule, '2026/ETU/12');
      expect(id!.key, isNot(contains('/')));
    });

    test('le nom et le prenom ne sont jamais la cle', () {
      // Une carte sans identifiant saisi bloque, quel que soit le nom lu.
      final draft = StudentBatchDraft(sourcePaths: ['amina_diallo.png']);
      expect(draft.canProceed, isFalse);
      expect(draft.keysToCheck, isEmpty);
    });
  });

  group('StudentBatchDraft', () {
    test('carte inedite : le lot peut avancer apres verification', () {
      final draft = _draftWith(['ETU-0001']);
      expect(draft.canProceed, isFalse, reason: 'historique non verifie');

      draft.applyHistory({_key('ETU-0001'): null}, DateTime(2026, 10, 4));
      expect(draft.cards.single.historyStatus, HistoryStatus.inedite);
      expect(draft.canProceed, isTrue);
    });

    test('carte deja imprimee : bloquee sans decision explicite', () {
      final draft = _draftWith(['ETU-0001', 'ETU-0002']);
      draft.applyHistory({
        _key('ETU-0001'): null,
        _key('ETU-0002'): _deja,
      }, DateTime(2026, 10, 4));

      final card = draft.cards[1];
      expect(card.historyStatus, HistoryStatus.dejaImprimee);
      expect(card.history!.printCount, 2);
      expect(card.history!.lastPrintedByName, 'jean_martin');
      expect(draft.canProceed, isFalse);
      expect(draft.blockingIssues().single, contains('deja imprimee'));
    });

    test('retirer la carte deja imprimee debloque le lot', () {
      final draft = _draftWith(['ETU-0001', 'ETU-0002']);
      draft.applyHistory({
        _key('ETU-0001'): null,
        _key('ETU-0002'): _deja,
      }, DateTime(2026, 10, 4));

      expect(draft.decide(1, CardDecision.retirer), isNull);
      expect(draft.canProceed, isTrue);
      expect(draft.cardsToPrint, hasLength(1));
    });

    test('reimpression avec motif acceptee et comptee', () {
      final draft = _draftWith(['ETU-0002']);
      draft.applyHistory({_key('ETU-0002'): _deja}, DateTime(2026, 10, 4));

      expect(
        draft.decide(0, CardDecision.reimprimer, reason: '  Carte perdue  '),
        isNull,
      );
      expect(draft.cards.single.reason, 'Carte perdue');
      expect(draft.reprintCount, 1);
      expect(draft.canProceed, isTrue);
    });

    test('reimpression refusee si le motif est vide', () {
      final draft = _draftWith(['ETU-0002']);
      draft.applyHistory({_key('ETU-0002'): _deja}, DateTime(2026, 10, 4));

      for (final reason in ['', '   ']) {
        expect(
          draft.decide(0, CardDecision.reimprimer, reason: reason),
          contains('motif'),
        );
      }
      expect(draft.cards.single.decision, CardDecision.aucune);
      expect(draft.canProceed, isFalse);
    });

    test('une carte inedite ne peut pas etre declaree reimpression', () {
      final draft = _draftWith(['ETU-0001']);
      draft.applyHistory({_key('ETU-0001'): null}, DateTime(2026, 10, 4));
      expect(draft.decide(0, CardDecision.reimprimer, reason: 'x'), isNotNull);
    });

    test('attente d\'approbation : bloquant', () {
      final draft = _draftWith(['ETU-0002']);
      draft.applyHistory({_key('ETU-0002'): _deja}, DateTime(2026, 10, 4));
      draft.decide(0, CardDecision.attenteApprobation);
      expect(draft.canProceed, isFalse);
    });

    test('corriger un identifiant invalide le controle de la carte', () {
      final draft = _draftWith(['ETU-0002']);
      draft.applyHistory({_key('ETU-0002'): _deja}, DateTime(2026, 10, 4));
      draft.decide(0, CardDecision.reimprimer, reason: 'Carte perdue');
      expect(draft.canProceed, isTrue);

      draft.setIdentifier(0, 'ETU-0003');
      final card = draft.cards.single;
      expect(card.historyStatus, HistoryStatus.nonVerifie);
      expect(card.decision, CardDecision.aucune);
      expect(card.reason, isEmpty);
      expect(draft.canProceed, isFalse);
    });

    test('une cle absente du resultat ne rend jamais la carte inedite', () {
      final draft = _draftWith(['ETU-0001', 'ETU-0002']);
      draft.applyHistory({_key('ETU-0001'): null}, DateTime(2026, 10, 4));
      expect(draft.cards[1].historyStatus, HistoryStatus.nonVerifie);
      expect(draft.canProceed, isFalse);
    });

    test('meme identifiant saisi deux fois : bloquant', () {
      final draft = _draftWith(['ETU-0001', 'etu-0001']);
      draft.applyHistory({_key('ETU-0001'): null}, DateTime(2026, 10, 4));
      expect(draft.duplicateIdentifiers, hasLength(1));
      expect(draft.canProceed, isFalse);
    });

    test('lot entierement retire : rien a imprimer', () {
      final draft = _draftWith(['ETU-0001']);
      draft.decide(0, CardDecision.retirer);
      expect(draft.blockingIssues(), contains('Aucune carte a imprimer.'));
    });
  });

  group('PrintHistoryService', () {
    test('document absent = inedite, document present = historique', () async {
      final service = PrintHistoryService.withReader(
        (key) async => key == 'matricule_ETU-0002'
            ? {
                'printCount': 3,
                'lastPrintedAt': Timestamp.fromDate(DateTime(2026, 9, 1)),
                'lastPrintedByName': 'jean_martin',
              }
            : null,
      );
      final result = await service.fetch([
        'matricule_ETU-0001',
        'matricule_ETU-0002',
      ]);
      expect(result['matricule_ETU-0001'], isNull);
      expect(result.containsKey('matricule_ETU-0001'), isTrue);
      expect(result['matricule_ETU-0002']!.printCount, 3);
    });

    test('hors ligne : refus, aucune carte declaree inedite', () async {
      final service = PrintHistoryService.withReader(
        (_) async => throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
        ),
      );
      await expectLater(
        service.fetch(['matricule_ETU-0001']),
        throwsA(
          isA<HistoryUnavailableException>().having(
            (e) => e.message,
            'message',
            contains('Connexion requise'),
          ),
        ),
      );
    });

    test('un seul echec suffit a refuser tout le lot', () async {
      final service = PrintHistoryService.withReader(
        (key) async => key == 'matricule_B' ? throw Exception('timeout') : null,
      );
      await expectLater(
        service.fetch(['matricule_A', 'matricule_B']),
        throwsA(isA<HistoryUnavailableException>()),
      );
    });
  });
}
