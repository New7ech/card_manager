import 'package:card_manager/core/services/card_identifier.dart';
import 'package:card_manager/core/services/card_text_parser.dart';
import 'package:card_manager/core/services/student_batch.dart';
import 'package:flutter_test/flutter_test.dart';

// Textes tels que lus sur les exemples de cartes (données fictives).
const _ujkz = '''
UJKZ
CARTE D'ETUDIANT
Année académique 2026-2027
MESRI
Nom : SAWADOGO
Né(e) le : 2008-02-07 à ouagadougou
INE : N04811420262
Statut : Etudiant
''';

const _sotraco = '''
SOTRACO Société de Transport en Commun
CARTE D'ABONNEMENT 610060603-OG
ORDINAIRE
U.J.K.Z OUAGADOUGOU, CISSIN
INE: N01188820261
STATUT: ÉTUDIANT
DÉLIVRÉE LE: 05/10/26
EXPIRE LE: 04/11/26
''';

void main() {
  test('carte UJKZ : universite + annee academique + INE', () {
    final card = CardTextParser.parse(_ujkz)!;
    expect(card.issuer, 'UJKZ');
    expect(card.period, '2026-2027');
    expect(card.ine, 'N04811420262');
    expect(card.identifier!.key, 'ine_UJKZ-2026-2027-N04811420262');
  });

  test('carte SOTRACO : emetteur SOTRACO (pas UJKZ) + date de delivrance', () {
    final card = CardTextParser.parse(_sotraco)!;
    expect(card.issuer, 'SOTRACO');
    expect(card.period, '20261005');
    expect(card.identifier!.value, 'SOTRACO-20261005-N01188820261');
  });

  test(
    'meme INE, carte d\'etudiant et abonnement : identifiants differents',
    () {
      final etu = CardTextParser.parse(
        _ujkz.replaceAll('N04811420262', 'N01188820261'),
      )!;
      final bus = CardTextParser.parse(_sotraco)!;
      expect(etu.identifier, isNot(bus.identifier));
    },
  );

  test('nouvelle annee ou abonnement renouvele : nouvelle carte (inedite)', () {
    final next = CardTextParser.parse(
      _ujkz.replaceAll('2026-2027', '2027-2028'),
    )!;
    expect(next.identifier, isNot(CardTextParser.parse(_ujkz)!.identifier));
    final renewed = CardTextParser.parse(
      _sotraco.replaceAll('05/10/26', '05/11/26'),
    )!;
    expect(
      renewed.identifier,
      isNot(CardTextParser.parse(_sotraco)!.identifier),
    );
  });

  test('meme carte re-photographiee : meme identifiant', () {
    final photo = _ujkz.replaceAll('\n', '  \n ').toLowerCase();
    expect(
      CardTextParser.parse(photo)!.identifier,
      CardTextParser.parse(_ujkz)!.identifier,
    );
  });

  test('erreurs OCR courantes corrigees dans l\'INE', () {
    final card = CardTextParser.parse(
      _ujkz.replaceAll('N04811420262', 'NO48II42O262'),
    )!;
    expect(card.ine, 'N04811420262');
  });

  test('autre universite : ETU ; sans annee ni date : pas d\'identifiant', () {
    const other =
        "UNIVERSITE X\nCARTE D'ETUDIANT\nAnnee 2026-2027\nINE N12345678901";
    expect(
      CardTextParser.parse(other)!.identifier!.value,
      'ETU-2026-2027-N12345678901',
    );
    final noPeriod = CardTextParser.parse(
      "CARTE D'ETUDIANT\nINE : N12345678901",
    )!;
    expect(noPeriod.period, isNull);
    expect(noPeriod.identifier, isNull);
  });

  test('aucun INE : rien de lu', () {
    expect(CardTextParser.parse('Carte de visite\nTel 70 00 00 00'), isNull);
  });

  test(
    'brouillon : INE lu prioritaire sur l\'empreinte, matricule saisi prioritaire',
    () {
      final draft = StudentBatchDraft(sourcePaths: ['a.png']);
      draft.setFingerprint(0, 'a' * 64);
      expect(draft.cards[0].identifier!.type, CardIdType.empreinte);
      draft.setDetected(0, CardTextParser.parse(_ujkz));
      expect(draft.cards[0].identifier!.type, CardIdType.ine);
      draft.setIdentifier(0, 'ETU-0001');
      expect(draft.cards[0].identifier!.type, CardIdType.matricule);
      draft.setIdentifier(0, '');
      expect(draft.cards[0].identifier!.type, CardIdType.ine);
    },
  );
}
