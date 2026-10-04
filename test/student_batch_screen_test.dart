// Écran « Classer carte d'étudiant » avec un historique simulé (fichiers et
// matricules fictifs, sans Firebase).
import 'dart:io';

import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/screens/student_batch_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late List<File> files;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cartes_fictives_');
    files = [
      for (var i = 0; i < 2; i++)
        await File('${tempDir.path}/carte_$i.png').writeAsBytes([i, 1, 2, 3]),
    ];
    AuthService.instance.setCurrentUserForTest(
      User(
        id: 'uid-test',
        username: 'amina_diallo',
        passwordHash: '',
        role: 'user',
        status: 'active',
        createdAt: DateTime(2026),
      ),
    );
  });

  tearDown(() async {
    AuthService.instance.setCurrentUserForTest(null);
    await tempDir.delete(recursive: true);
  });

  ElevatedButton pdfButton(WidgetTester tester) =>
      tester.widget<ElevatedButton>(
        find.ancestor(
          of: find.text('Generer le PDF'),
          matching: find.byWidgetPredicate((w) => w is ElevatedButton),
        ),
      );

  Future<void> pumpScreen(
    WidgetTester tester,
    PrintHistoryService history,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: StudentBatchScreen(files: files, historyService: history),
        ),
      );
      // Laisse le calcul des hash (E/S réelles) se terminer.
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
  }

  Future<void> enterMatricules(WidgetTester tester) async {
    await tester.enterText(
      find.byKey(const ValueKey('identifiant_0')),
      'ETU-0001',
    );
    await tester.enterText(
      find.byKey(const ValueKey('identifiant_1')),
      'ETU-0002',
    );
    await tester.pump();
  }

  testWidgets('carte deja imprimee : PDF bloque jusqu\'a la decision', (
    tester,
  ) async {
    final history = PrintHistoryService.withReader(
      (key) async => key == 'matricule_ETU-0002'
          ? {
              'printCount': 1,
              'lastPrintedAt': Timestamp.fromDate(DateTime(2026, 9, 1)),
              'lastPrintedByName': 'jean_martin',
            }
          : null,
    );
    await pumpScreen(tester, history);
    expect(pdfButton(tester).onPressed, isNull, reason: 'non identifiees');

    await enterMatricules(tester);
    expect(pdfButton(tester).onPressed, isNull, reason: 'non verifiees');

    await tester.tap(find.text('Verifier'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Inedite'), findsOneWidget);
    expect(find.textContaining('Deja imprimee 1 fois'), findsOneWidget);
    expect(find.textContaining('jean_martin'), findsOneWidget);
    expect(pdfButton(tester).onPressed, isNull, reason: 'decision requise');

    await tester.tap(find.text('Retirer du lot').last);
    await tester.pump();
    expect(pdfButton(tester).onPressed, isNotNull);
  });

  testWidgets('hors ligne : verification refusee, PDF toujours bloque', (
    tester,
  ) async {
    final history = PrintHistoryService.withReader(
      (_) async => throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      ),
    );
    await pumpScreen(tester, history);
    await enterMatricules(tester);

    await tester.tap(find.text('Verifier'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Connexion requise'), findsOneWidget);
    expect(find.text('Inedite'), findsNothing);
    expect(pdfButton(tester).onPressed, isNull);
  });
}
