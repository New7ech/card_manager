// Fenêtres de saisie de motif : aucune erreur après fermeture (le champ de
// texte ne doit pas être libéré pendant l'animation de fermeture).
import 'package:card_manager/screens/conflict_reasons_dialog.dart';
import 'package:card_manager/screens/reason_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Écran minimal avec un bouton qui ouvre la fenêtre et garde le résultat.
Future<void> _pumpOpener(
  WidgetTester tester,
  Future<Object?> Function(BuildContext context) open,
  void Function(Object? result) onResult,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: ElevatedButton(
            onPressed: () async => onResult(await open(context)),
            child: const Text('Ouvrir'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Ouvrir'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('motif : saisie validee, fermeture sans erreur', (tester) async {
    Object? result = 'non defini';
    await _pumpOpener(
      tester,
      (context) => askReason(context, title: 'Motif', hint: 'Ex'),
      (r) => result = r,
    );
    await tester.enterText(find.byType(TextField), 'Carte perdue');
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, 'Carte perdue');
  });

  testWidgets('motif : annulation, fermeture sans erreur', (tester) async {
    Object? result = 'non defini';
    await _pumpOpener(
      tester,
      (context) => askReason(context, title: 'Motif', hint: 'Ex'),
      (r) => result = r,
    );
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, isNull);
  });

  testWidgets('conflits : motifs par carte, fermeture sans erreur', (
    tester,
  ) async {
    Object? result;
    await _pumpOpener(
      tester,
      (context) => askConflictReasons(context, [
        'matricule_ETU-0001',
        'empreinte_9F86D081884C7D659A2FEAA0C55AD015',
      ]),
      (r) => result = r,
    );
    expect(find.textContaining('ETU-0001'), findsOneWidget);
    expect(find.textContaining('empreinte 9F86D081'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Perdue');
    await tester.enterText(find.byType(TextField).last, 'Abimee');
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, {
      'matricule_ETU-0001': 'Perdue',
      'empreinte_9F86D081884C7D659A2FEAA0C55AD015': 'Abimee',
    });
  });
}
