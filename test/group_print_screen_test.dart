// Écran d'impression groupée : total, paiement de test, PDF seulement après
// paiement (fichiers en mémoire, sans Firebase).
import 'dart:convert';

import 'package:card_manager/screens/group_print_screen.dart';
import 'package:card_manager/screens/login_screen.dart';
import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<XFile> _files(int count, {String prefix = 'carte'}) => [
  for (var i = 1; i <= count; i++)
    XFile.fromData(utf8.encode('$prefix-$i'), name: '${prefix}_$i.jpg'),
];

Future<void> _pump(WidgetTester tester, List<List<XFile>> picks) async {
  // Grand écran logique : toute la liste (cartes, total, boutons) est bâtie.
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final queue = [...picks];
  await tester.pumpWidget(
    MaterialApp(
      home: GroupPrintScreen(pickFiles: () async => queue.removeAt(0)),
    ),
  );
}

Future<void> _addCards(WidgetTester tester) async {
  await tester.tap(find.text('Ajouter des cartes'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('7 cartes : 875 FCFA, pas de PDF avant paiement', (
    tester,
  ) async {
    await _pump(tester, [_files(7)]);
    expect(find.textContaining('MODE TEST'), findsOneWidget);
    await _addCards(tester);
    expect(find.text('Total : 875 FCFA'), findsOneWidget);
    expect(find.text('Payer 875 FCFA'), findsOneWidget);
    expect(find.text('Enregistrer le PDF'), findsNothing);
    expect(find.text("Envoyer à l'imprimerie"), findsNothing);
  });

  testWidgets('doublons ecartes a l ajout', (tester) async {
    await _pump(tester, [_files(3), _files(4)]);
    await _addCards(tester);
    await _addCards(tester);
    expect(find.text('Total : 500 FCFA'), findsOneWidget);
    expect(find.textContaining('3 doublon(s)'), findsOneWidget);
  });

  testWidgets('refus simule : toujours pas de PDF', (tester) async {
    await _pump(tester, [_files(7)]);
    await _addCards(tester);
    await tester.tap(find.text('Payer 875 FCFA'));
    await tester.pumpAndSettle();
    expect(find.text('Paiement en mode test'), findsOneWidget);
    await tester.tap(find.text('Simuler un refus'));
    await tester.pumpAndSettle();
    expect(find.text('Enregistrer le PDF'), findsNothing);
    expect(find.text('Payer 875 FCFA'), findsOneWidget);
    expect(find.byTooltip('Retirer'), findsNWidgets(7));
  });

  testWidgets('paiement simule : PDF disponible, liste figee', (tester) async {
    await _pump(tester, [_files(7)]);
    await _addCards(tester);
    await tester.tap(find.text('Payer 875 FCFA'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simuler le paiement'));
    await tester.pumpAndSettle();
    expect(find.text('Enregistrer le PDF'), findsOneWidget);
    expect(find.text("Envoyer à l'imprimerie"), findsOneWidget);
    expect(find.text('Payé (simulation, mode test)'), findsOneWidget);
    expect(find.byTooltip('Retirer'), findsNothing);
    expect(find.text('Ajouter des cartes'), findsNothing);
  });

  testWidgets('connexion : acces etudiant sans compte', (tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    final button = find.text('Étudiant : imprimer les cartes de mon groupe');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(GroupPrintScreen), findsOneWidget);
  });
}
