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

    test('numero saisi different du numero lu : signale, historique du '
        'numero lu verifie aussi', () {
      const read = DetectedCard(
        issuer: 'UJKZ',
        period: '2026-2027',
        ine: 'N04811420262',
      );
      final draft = _draftWith(['ETU-0009'])..setDetected(0, read);
      final card = draft.cards.single;
      final readKey = read.identifier!.key;
      expect(card.replacedReading, read.identifier!.value);
      expect(draft.keysToCheck, [_key('ETU-0009'), readKey]);

      // Sans réponse pour le numéro lu : rien n'est déclaré inédit.
      draft.applyHistory({_key('ETU-0009'): null}, DateTime(2026, 10, 4));
      expect(card.historyStatus, HistoryStatus.nonVerifie);
      draft.applyHistory({
        _key('ETU-0009'): null,
        readKey: _deja,
      }, DateTime(2026, 10, 4));
      expect(card.historyStatus, HistoryStatus.dejaImprimee);

      // Le numéro lu recopié à la main n'est pas un écart.
      draft.setIdentifier(0, 'N04811420262');
      expect(card.replacedReading, isNull);
      draft.setIdentifier(0, '');
      expect(card.replacedReading, isNull);
      expect(draft.keysToCheck, [readKey]);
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

  group('identifiant automatique (empreinte du fichier)', () {
    const sha1 =
        '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08';
    const sha2 =
        '60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752';

    test('sans saisie, la carte est identifiee par son empreinte', () {
      final draft = StudentBatchDraft(sourcePaths: ['a.png']);
      expect(draft.cards.single.identifier, isNull);
      draft.setFingerprint(0, sha1);
      final id = draft.cards.single.identifier!;
      expect(id.type, CardIdType.empreinte);
      expect(id.key, 'empreinte_9F86D081884C7D659A2FEAA0C55AD015');
      expect(id.label, 'empreinte 9F86D081');
      expect(draft.keysToCheck, [id.key]);
    });

    test('meme fichier, meme empreinte : la reimpression est detectee', () {
      final first = StudentBatchDraft(sourcePaths: ['a.png'])
        ..setFingerprint(0, sha1);
      final later = StudentBatchDraft(sourcePaths: ['copie_de_a.png'])
        ..setFingerprint(0, sha1);
      expect(
        later.cards.single.identifier!.key,
        first.cards.single.identifier!.key,
      );
      later.applyHistory({
        later.cards.single.identifier!.key: PrintHistoryEntry(
          printCount: 1,
          lastPrintedAt: DateTime(2026, 9, 1),
          lastPrintedByName: 'jean_martin',
        ),
      }, DateTime(2026, 10, 5));
      expect(later.cards.single.historyStatus, HistoryStatus.dejaImprimee);
      expect(later.canProceed, isFalse);
    });

    test("un matricule saisi remplace l'empreinte ; l'effacer la retablit", () {
      final draft = StudentBatchDraft(sourcePaths: ['a.png'])
        ..setFingerprint(0, sha1);
      draft.setIdentifier(0, 'ETU-0001');
      expect(draft.cards.single.identifier!.type, CardIdType.matricule);
      draft.setIdentifier(0, '');
      expect(draft.cards.single.identifier!.type, CardIdType.empreinte);
    });

    test('matricule invalide : bloquant meme avec une empreinte', () {
      final draft = StudentBatchDraft(sourcePaths: ['a.png'])
        ..setFingerprint(0, sha1);
      draft.setIdentifier(0, 'AB');
      expect(draft.cards.single.identifier, isNull);
      expect(draft.canProceed, isFalse);
    });

    test('fichiers differents : empreintes differentes', () {
      final draft = StudentBatchDraft(sourcePaths: ['a.png', 'b.png'])
        ..setFingerprint(0, sha1)
        ..setFingerprint(1, sha2);
      expect(draft.duplicateIdentifiers, isEmpty);
      expect(draft.keysToCheck.toSet(), hasLength(2));
    });

    test("libelle d'une cle : matricule ou empreinte courte", () {
      expect(CardIdentifier.labelOfKey('matricule_ETU-0001'), 'ETU-0001');
      expect(
        CardIdentifier.labelOfKey('empreinte_9F86D081884C7D659A2FEAA0C55AD015'),
        'empreinte 9F86D081',
      );
      expect(
        CardIdentifier.labelOfKey('matricule_2026%2FETU%2F12'),
        '2026/ETU/12',
      );
    });
  });
}
