// Écran « Classer carte d'étudiant » avec un historique simulé (fichiers et
// matricules fictifs, sans Firebase).
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:cross_file/cross_file.dart';
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/screens/duplication_dialog.dart';
import 'package:card_manager/screens/student_batch_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_batch_backend.dart';
import 'helpers/memory_draft_store.dart';
import 'helpers/temp_directory.dart';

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
        role: 'user',
        status: 'active',
        createdAt: DateTime(2026),
      ),
    );
  });

  tearDown(() async {
    AuthService.instance.setCurrentUserForTest(null);
    await deleteTempDirectory(tempDir);
  });

  // Depuis l'étape 3, le PDF n'est généré qu'après « Valider le lot »
  // (contrôle serveur) : c'est ce bouton qui est bloqué tant qu'une décision
  // manque.
  ElevatedButton submitButton(WidgetTester tester) =>
      tester.widget<ElevatedButton>(
        find.ancestor(
          of: find.text('Valider le lot'),
          matching: find.byWidgetPredicate((w) => w is ElevatedButton),
        ),
      );

  Future<void> pumpScreen(
    WidgetTester tester,
    PrintHistoryService history, {
    BatchService? batches,
  }) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: StudentBatchScreen(
            files: files.map((f) => XFile(f.path)).toList(),
            historyService: history,
            batchService: batches,
            draftStore: MemoryDraftStore(),
          ),
        ),
      );
      // Laisse le calcul des hash (E/S réelles) se terminer.
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    // Poste chargé : attend la fin réelle des lectures de fichiers.
    for (
      var i = 0;
      i < 100 && find.bySubtype<ProgressIndicator>().evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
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

  testWidgets('carte deja imprimee : validation bloquee jusqu\'a la decision', (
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
    expect(submitButton(tester).onPressed, isNull, reason: 'non identifiees');

    await enterMatricules(tester);
    expect(submitButton(tester).onPressed, isNull, reason: 'non verifiees');

    await tester.tap(find.text('Verifier'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Inedite'), findsOneWidget);
    expect(find.textContaining('Deja imprimee 1 fois'), findsOneWidget);
    expect(find.textContaining('jean_martin'), findsOneWidget);
    expect(submitButton(tester).onPressed, isNull, reason: 'decision requise');

    // Bouton « Retirer du lot » de la 2e carte (déjà imprimée).
    final secondCard = find.ancestor(
      of: find.byKey(const ValueKey('identifiant_1')),
      matching: find.byType(Card),
    );
    final removeButton = find.descendant(
      of: secondCard,
      matching: find.text('Retirer du lot'),
    );
    await tester.ensureVisible(removeButton);
    await tester.pump();
    await tester.tap(removeButton);
    await tester.pump();
    expect(submitButton(tester).onPressed, isNotNull);
  });

  testWidgets('hors ligne : verification refusee, validation bloquee', (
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
    expect(submitButton(tester).onPressed, isNull);
  });

  testWidgets(
    'validation : le lot passe en controle ; hors ligne il reste brouillon',
    (tester) async {
      final history = PrintHistoryService.withReader((_) async => null);
      final backend = MemoryBatchBackend()..offline = true;
      await pumpScreen(tester, history, batches: BatchService(backend));
      await enterMatricules(tester);
      await tester.tap(find.text('Verifier'));
      await tester.pump();
      await tester.pump();

      await tester.tap(find.text('Valider le lot'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Connexion requise'), findsOneWidget);
      expect(find.textContaining('Etat du lot : Brouillon'), findsOneWidget);

      expect(backend.batches, isEmpty);

      backend.offline = false;
      await tester.tap(find.text('Valider le lot'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Etat du lot : Controle'), findsOneWidget);
      expect(find.textContaining(backend.batches.keys.single), findsOneWidget);
      expect(find.text('Preparer le PDF'), findsOneWidget);
    },
  );

  testWidgets("sans aucune saisie : le meme fichier est reconnu deja imprime", (
    tester,
  ) async {
    // Empreinte attendue du 2e fichier (identifiant automatique).
    final bytes = await tester.runAsync(() => files[1].readAsBytes());
    final key =
        'empreinte_${sha256.convert(bytes!).toString().toUpperCase().substring(0, 32)}';
    final history = PrintHistoryService.withReader(
      (k) async => k == key
          ? {
              'printCount': 2,
              'lastPrintedAt': Timestamp.fromDate(DateTime(2026, 9, 1)),
              'lastPrintedByName': 'jean_martin',
            }
          : null,
    );
    await pumpScreen(tester, history);
    expect(find.textContaining('Identifiant automatique'), findsNWidgets(2));

    await tester.tap(find.text('Verifier'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Inedite'), findsOneWidget);
    expect(find.textContaining('Deja imprimee 2 fois'), findsOneWidget);
    expect(submitButton(tester).onPressed, isNull, reason: 'decision requise');
  });

  testWidgets("reimpression : saisir le motif et valider ne plante pas", (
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
    await enterMatricules(tester);
    await tester.tap(find.text('Verifier'));
    await tester.pump();
    await tester.pump();

    final button = find.text('Reimprimer (motif)');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Carte perdue');
    await tester.tap(find.text('Valider'));
    // Fermeture complète de la fenêtre (animation comprise).
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('Reimpression : Carte perdue'), findsOneWidget);
    expect(submitButton(tester).onPressed, isNotNull);
  });

  testWidgets("approbation exigee : pas de PDF, carte en attente affichee", (
    tester,
  ) async {
    final history = PrintHistoryService.withReader((_) async => null);
    final backend = MemoryBatchBackend()..approvalRequired = true;
    await pumpScreen(tester, history, batches: BatchService(backend));
    await enterMatricules(tester);
    await tester.tap(find.text('Verifier'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Valider le lot'));
    await tester.pumpAndSettle();
    backend.batches.values.single['reasons'] = {
      'matricule_ETU-0002': 'Carte perdue',
    };

    await tester.tap(find.text('Preparer le PDF'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining("En attente d'un administrateur : ETU-0002"),
      findsOneWidget,
    );
    expect(find.textContaining('Etat du lot : Controle'), findsOneWidget);
    expect(backend.batches.values.single['status'], 'controle');
  });

  testWidgets('carte de visite : motif obligatoire pour valider', (
    tester,
  ) async {
    DuplicationRequest? request;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => request = await askDuplication(context),
            child: const Text('Ouvrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Ouvrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(find.text('Nombre de copies'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Commande boutique');
    await tester.pump();
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(request, (copies: 10, reason: 'Commande boutique'));
  });
}
