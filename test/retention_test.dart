// Conservation, PDF privés, rapport OCR et format d'export (sans Firebase).
import 'dart:convert';
import 'dart:io';

import 'package:card_manager/core/services/organisation_export.dart';
import 'package:card_manager/core/services/private_pdfs.dart';
import 'package:card_manager/core/services/retention.dart';
import 'package:card_manager/screens/admin_data_tab.dart';
import 'package:card_manager/screens/ocr_report.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('durees', () {
    test('par defaut 120 et 365 jours, comme les regles', () {
      final p = RetentionPeriods.fromOrganisation({});
      expect((p.journalDays, p.cardDays), (120, 365));
      expect(
        p.journalEnd.toDate().difference(DateTime.now()).inHours,
        closeTo(120 * 24, 1),
      );
    });

    test('memes choix que firestore.rules', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(
        rules,
        contains('journalDays in ${RetentionPeriods.journalChoices}'),
      );
      expect(rules, contains('cardDays in ${RetentionPeriods.cardChoices}'));
      expect(
        const RetentionPeriods(journalDays: 730, cardDays: 365).isValid,
        isFalse,
      );
    });

    testWidgets('enregistrement bloque si l\'historique dure moins', (
      tester,
    ) async {
      Future<bool> enabled(RetentionPeriods? edited) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RetentionForm(
                saved: const RetentionPeriods(),
                edited: edited,
                enabled: true,
                onChanged: (_) {},
                onSave: (_) {},
              ),
            ),
          ),
        );
        return tester.widget<FilledButton>(find.byType(FilledButton)).enabled;
      }

      expect(await enabled(null), isFalse);
      expect(await enabled(const RetentionPeriods(journalDays: 180)), isTrue);
      expect(await enabled(const RetentionPeriods(journalDays: 730)), isFalse);
    });
  });

  group('PDF prives', () {
    late Directory dir;
    late PrivatePdfs pdfs;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pdf_prives');
      pdfs = PrivatePdfs(() async => dir);
    });
    tearDown(() => dir.delete(recursive: true));

    test('demarrage : seul le PDF du brouillon en cours est garde', () async {
      final kept = await pdfs.write('lot_a_1.pdf', [1]);
      final orphan = await pdfs.write('lot_b_1.pdf', [1]);
      await File(
        '${dir.path}/brouillon_lot_etudiant_x.json',
      ).writeAsString(json.encode({'pdfPath': kept.path}));
      await pdfs.sweep();
      expect(kept.existsSync(), isTrue);
      expect(orphan.existsSync(), isFalse);
    });

    test('brouillon illisible : rien n\'est efface', () async {
      final pdf = await pdfs.write('lot_a_1.pdf', [1]);
      await File('${dir.path}/brouillon_x.json').writeAsString('{abime');
      await pdfs.sweep();
      expect(pdf.existsSync(), isTrue);
    });

    test('lot termine ailleurs : seulement ses PDF', () async {
      final mine = await pdfs.write('lot_a_1.pdf', [1]);
      final other = await pdfs.write('lot_ab_1.pdf', [1]);
      await pdfs.deleteForBatch('a');
      expect(mine.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      await pdfs.delete(mine.path); // Déjà effacé : aucune erreur.
    });
  });

  test('rapport OCR : aucun nom par defaut', () {
    final result = {
      'total_cards': 2,
      'students': [
        {'nom': 'FICTIF', 'prenom': 'Awa', 'page': 1, 'index': 3},
      ],
    };
    final text = ocrReportText(result);
    expect(text, contains('Cartes non reconnues : 1'));
    expect(text, contains('Page 1, position 3'));
    expect(text, isNot(contains('FICTIF')));
    expect(text, isNot(contains('Awa')));
    expect(ocrReportText(result, withNames: true), contains('FICTIF Awa'));
  });

  test('export : dates lisibles par d\'autres outils', () {
    final bytes = OrganisationExport.encode({
      'cards': [
        {'expireAt': Timestamp.fromDate(DateTime.utc(2027, 1, 2))},
      ],
    });
    final data = json.decode(utf8.decode(bytes)) as Map;
    expect(
      ((data['cards'] as List).single as Map)['expireAt'],
      '2027-01-02T00:00:00.000Z',
    );
  });

  test('Android : ni sauvegarde Google, ni transfert d\'appareil', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, contains('android:allowBackup="false"'));
    expect(manifest, contains('@xml/data_extraction_rules'));
  });
}
