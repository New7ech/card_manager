// Écran d'impression groupée : total, paiement de test, PDF seulement après
// paiement (fichiers en mémoire, sans Firebase).
import 'dart:convert';

import 'dart:io';
import 'dart:typed_data';

import 'package:card_manager/core/services/group_print_receipts.dart';
import 'package:card_manager/screens/group_print_screen.dart';
import 'package:card_manager/screens/login_screen.dart';
import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<XFile> _files(int count, {String prefix = 'carte'}) => [
  for (var i = 1; i <= count; i++)
    XFile.fromData(utf8.encode('$prefix-$i'), name: '${prefix}_$i.jpg'),
];

/// Reçus gardés en mémoire (pas de fichiers dans un test d'écran).
class _MemoryReceipts extends GroupPrintReceiptStore {
  _MemoryReceipts() : super(() async => Directory.systemTemp);

  final receipts = <GroupPrintReceipt>[];

  @override
  bool get isAvailable => true;

  @override
  Future<GroupPrintReceipt?> save({
    required String reference,
    required int cardCount,
    required int amountFcfa,
    required String transactionId,
    required bool testMode,
    required List<int> pdfBytes,
  }) async {
    final receipt = GroupPrintReceipt(
      reference: reference,
      cardCount: cardCount,
      amountFcfa: amountFcfa,
      transactionId: transactionId,
      testMode: testMode,
      paidAt: DateTime(2026, 12, 31, 10),
      pdfPath: '/memoire/$reference.pdf',
    );
    receipts.add(receipt);
    return receipt;
  }

  @override
  Future<List<GroupPrintReceipt>> list() async => [...receipts];

  @override
  Future<void> delete(GroupPrintReceipt receipt) async =>
      receipts.removeWhere((r) => r.reference == receipt.reference);
}

Future<Uint8List> _fakePdf(List<XFile> files, String trace) async =>
    Uint8List.fromList(utf8.encode('%PDF fictif ${files.length}'));

Future<void> _pump(
  WidgetTester tester,
  List<List<XFile>> picks, {
  _MemoryReceipts? store,
}) async {
  // Grand écran logique : toute la liste (cartes, total, boutons) est bâtie.
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final queue = [...picks];
  await tester.pumpWidget(
    MaterialApp(
      home: GroupPrintScreen(
        key: UniqueKey(), // écran neuf à chaque appel, comme en revenant
        pickFiles: () async => queue.removeAt(0),
        receiptStore: store ?? _MemoryReceipts(),
        buildPdf: _fakePdf,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _payAll(WidgetTester tester) async {
  await tester.tap(find.textContaining('Payer '));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Simuler le paiement'));
  await tester.pumpAndSettle();
}

Future<void> _addCards(WidgetTester tester) async {
  await tester.tap(find.text('Ajouter des cartes'));
  await tester.pumpAndSettle();
}

void main() {
  _persistenceTests();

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

void _persistenceTests() {
  testWidgets('apres paiement : PDF garde sur le telephone', (tester) async {
    final store = _MemoryReceipts();
    await _pump(tester, [_files(7)], store: store);
    await _addCards(tester);
    await _payAll(tester);
    expect(store.receipts, hasLength(1));
    expect(store.receipts.single.amountFcfa, 875);
    expect(store.receipts.single.cardCount, 7);
    expect(find.textContaining('PDF gardé sur ce téléphone'), findsOneWidget);
  });

  testWidgets('en revenant : le PDF paye est retrouve, puis retire', (
    tester,
  ) async {
    final store = _MemoryReceipts();
    await _pump(tester, [_files(7)], store: store);
    await _addCards(tester);
    await _payAll(tester);
    final reference = store.receipts.single.reference;

    // Le groupe quitte l'écran, puis revient : nouvel écran, même téléphone.
    await _pump(tester, [], store: store);
    expect(find.text('PDF déjà payés sur ce téléphone'), findsOneWidget);
    expect(find.text(reference), findsOneWidget);
    expect(find.textContaining('7 carte(s) · 875 FCFA'), findsOneWidget);

    await tester.tap(find.text('Retirer'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Retirer').last);
    await tester.pumpAndSettle();
    expect(store.receipts, isEmpty);
    expect(find.text('PDF déjà payés sur ce téléphone'), findsNothing);
  });

  testWidgets('quitter apres paiement garde : sans confirmation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final store = _MemoryReceipts();
    final picks = [_files(3)];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => GroupPrintScreen(
                  pickFiles: () async => picks.removeAt(0),
                  receiptStore: store,
                  buildPdf: _fakePdf,
                ),
              ),
            ),
            child: const Text('ouvrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await _addCards(tester);
    await _payAll(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Quitter ?'), findsNothing);
    expect(find.byType(GroupPrintScreen), findsNothing);
  });
}
