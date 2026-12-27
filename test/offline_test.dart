// Hors ligne : brouillon local, refus de finalisation sans connexion,
// resynchronisation sur l'état serveur (fichiers et matricules fictifs).
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/batch_state.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/core/services/student_batch.dart';
import 'package:card_manager/core/services/student_draft_store.dart';
import 'package:card_manager/screens/student_batch_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/memory_batch_backend.dart';
import 'helpers/memory_draft_store.dart';
import 'helpers/temp_directory.dart';

final _offlineHistory = PrintHistoryService.withReader(
  (_) async =>
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
);

/// Fenêtre « Enregistrer sous » simulée : [answer] = emplacement choisi
/// (`null` = l'utilisateur annule).
class _FakeSavePicker extends FilePicker {
  String? answer;
  List<int>? savedBytes;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    if (answer != null) savedBytes = bytes;
    return answer;
  }
}

/// Stockage des lots entièrement hors ligne.
BatchService _offlineBatches() =>
    BatchService(MemoryBatchBackend()..offline = true);

void main() {
  late Directory tempDir;
  late StudentDraftStore store;
  late MemoryDraftStore memory;
  late List<File> files;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('brouillon_');
    store = StudentDraftStore(() async => tempDir);
    memory = MemoryDraftStore();
    files = [
      for (var i = 0; i < 2; i++)
        await File('${tempDir.path}/carte_$i.png').writeAsBytes([i, 9, 9]),
    ];
    AuthService.instance.setCurrentUserForTest(
      User(
        id: 'uid-user',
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

  group('StudentDraftStore', () {
    test('un autre compte ne voit ni n\'efface le brouillon', () async {
      final a = StudentDraftStore(() async => tempDir, account: 'uid-a');
      final b = StudentDraftStore(() async => tempDir, account: 'uid-b');
      await a.save(
        StudentBatchDraft(sourcePaths: files.map((f) => f.path).toList()),
      );
      expect(await b.load(), isNull);
      await b.clear();
      expect((await a.load())!.sourcePaths, hasLength(files.length));
    });

    test('le magasin suit le compte connecte', () {
      final current = StudentDraftStore.instance;
      expect(StudentDraftStore.instance, same(current));
      AuthService.instance.setCurrentUserForTest(null);
      expect(StudentDraftStore.instance, isNot(same(current)));
    });

    test('sauvegarde et reprise : identifiants et retraits conserves, '
        'historique a revérifier', () async {
      final draft = StudentBatchDraft(
        sourcePaths: files.map((f) => f.path).toList(),
        exactDuplicatesRemoved: 1,
      );
      draft.setIdentifier(0, 'ETU-0001');
      draft.setIdentifier(1, 'ETU-0002');
      draft.decide(1, CardDecision.retirer);
      await store.save(draft, batchId: 'lot-1', status: BatchStatus.controle);

      final saved = await store.load();
      expect(saved!.batchId, 'lot-1');
      expect(saved.status, BatchStatus.controle);
      expect(saved.exactDuplicatesRemoved, 1);

      final restored = saved.toDraft();
      expect(restored.cards[0].identifier!.value, 'ETU-0001');
      expect(restored.cards[1].isRemoved, isTrue);
      // Jamais d'historique local : tout est à revérifier en ligne.
      expect(
        restored.cards.every(
          (c) => c.historyStatus == HistoryStatus.nonVerifie,
        ),
        isTrue,
      );
      expect(restored.canProceed, isFalse);
    });

    test('images disparues ecartees et comptees', () async {
      final draft = StudentBatchDraft(
        sourcePaths: files.map((f) => f.path).toList(),
      );
      await store.save(draft);
      await files[0].delete();
      final saved = await store.load();
      expect(saved!.sourcePaths, [files[1].path]);
      expect(saved.missingFiles, 1);
    });

    test('fichier absent ou corrompu : aucun brouillon', () async {
      expect(await store.load(), isNull);
      await File(
        '${tempDir.path}/brouillon_lot_etudiant.json',
      ).writeAsString('{pas du json');
      expect(await store.load(), isNull);
      await store.clear();
    });
  });

  // Laisse les E/S réelles (fichiers) se terminer, puis traite les rappels
  // dans la zone de test.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
    }
  }

  Future<SavedStudentDraft?> savedDraft(
    WidgetTester tester,
    StudentBatchDraft draft, {
    String? batchId,
    BatchStatus status = BatchStatus.brouillon,
  }) {
    return memory
        .save(draft, batchId: batchId, status: status)
        .then((_) => memory.load());
  }

  Future<void> pump(WidgetTester tester, StudentBatchScreen screen) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: screen));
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

  Future<void> tapAndSettle(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await settle(tester);
  }

  testWidgets('brouillon prepare entierement hors ligne et sauvegarde', (
    tester,
  ) async {
    await pump(
      tester,
      StudentBatchScreen(
        files: files.map((f) => XFile(f.path)).toList(),
        historyService: _offlineHistory,
        batchService: _offlineBatches(),
        draftStore: memory,
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('identifiant_0')),
      'ETU-0001',
    );
    await settle(tester);

    final saved = await memory.load();
    expect(saved!.identifiers.first, 'ETU-0001');
    expect(saved.status, BatchStatus.brouillon);

    // La vérification exige une connexion : aucune carte déclarée inédite.
    await tester.enterText(
      find.byKey(const ValueKey('identifiant_1')),
      'ETU-0002',
    );
    await tester.pump();
    await tapAndSettle(tester, 'Verifier');
    expect(find.textContaining('Connexion requise'), findsOneWidget);
    expect(find.text('Inedite'), findsNothing);
  });

  testWidgets('reprise : l\'etat du lot est relu sur le serveur', (
    tester,
  ) async {
    final draft = StudentBatchDraft(
      sourcePaths: files.map((f) => f.path).toList(),
    );
    draft.setIdentifier(0, 'ETU-0001');
    draft.setIdentifier(1, 'ETU-0002');
    final saved = await savedDraft(
      tester,
      draft,
      batchId: 'lot-1',
      status: BatchStatus.controle,
    );

    await pump(
      tester,
      StudentBatchScreen(
        saved: saved,
        historyService: _offlineHistory,
        // En ligne : le serveur indique que le lot a été envoyé entre-temps.
        batchService: BatchService(
          MemoryBatchBackend()
            ..batches['lot-1'] = {'status': 'envoye_imprimerie'},
        ),
        draftStore: memory,
      ),
    );
    await settle(tester);
    expect(
      find.textContaining("Etat du lot : Envoye a l'imprimerie"),
      findsOneWidget,
    );
    expect(find.text("Confirmer l'impression"), findsOneWidget);
  });

  testWidgets('confirmation hors ligne refusee : le lot reste dans son etat', (
    tester,
  ) async {
    final draft = StudentBatchDraft(
      sourcePaths: files.map((f) => f.path).toList(),
    );
    draft.setIdentifier(0, 'ETU-0001');
    draft.setIdentifier(1, 'ETU-0002');
    final saved = await savedDraft(
      tester,
      draft,
      batchId: 'lot-1',
      status: BatchStatus.enregistreLocal,
    );

    await pump(
      tester,
      StudentBatchScreen(
        saved: saved,
        historyService: _offlineHistory,
        // Hors ligne : ni écriture, ni lecture d'état possibles.
        batchService: _offlineBatches(),
        draftStore: memory,
      ),
    );
    await tapAndSettle(tester, "Confirmer l'impression");
    await tapAndSettle(tester, 'Confirmer');

    expect(find.textContaining('Connexion requise'), findsOneWidget);
    expect(
      find.textContaining('Etat du lot : Enregistre localement'),
      findsOneWidget,
    );
    await settle(tester);
    final after = await memory.load();
    expect(after!.status, BatchStatus.enregistreLocal);
  });

  testWidgets(
    'validation sans reponse sur un nouveau lot : reste un brouillon',
    (tester) async {
      await pump(
        tester,
        StudentBatchScreen(
          files: files.map((f) => XFile(f.path)).toList(),
          historyService: PrintHistoryService.withReader((_) async => null),
          batchService: _offlineBatches(),
          draftStore: memory,
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('identifiant_0')),
        'ETU-0001',
      );
      await tester.enterText(
        find.byKey(const ValueKey('identifiant_1')),
        'ETU-0002',
      );
      await tester.pump();
      await tapAndSettle(tester, 'Verifier');
      await tapAndSettle(tester, 'Valider le lot');

      // Aucun identifiant de lot recu : rien n'est suppose valide.
      expect(find.textContaining('Etat du lot : Brouillon'), findsOneWidget);
      expect(find.text('Valider le lot'), findsOneWidget);
    },
  );

  testWidgets('reponse perdue apres transition serveur : ecran resynchronise', (
    tester,
  ) async {
    final draft = StudentBatchDraft(
      sourcePaths: files.map((f) => f.path).toList(),
    );
    draft.setIdentifier(0, 'ETU-0001');
    draft.setIdentifier(1, 'ETU-0002');
    final saved = await savedDraft(
      tester,
      draft,
      batchId: 'lot-1',
      status: BatchStatus.controle,
    );
    // Le serveur applique « contrôlé -> brouillon » mais la réponse se perd.
    final backend = MemoryBatchBackend()
      ..batches['lot-1'] = {'status': 'controle'}
      ..loseResponse = true;
    await pump(
      tester,
      StudentBatchScreen(
        saved: saved,
        historyService: _offlineHistory,
        batchService: BatchService(backend),
        draftStore: memory,
      ),
    );
    await settle(tester);
    expect(find.textContaining('Etat du lot : Controle'), findsOneWidget);

    await tapAndSettle(tester, 'Modifier');

    expect(find.textContaining('Etat du lot : Brouillon'), findsOneWidget);
    expect(find.textContaining('selon le serveur'), findsOneWidget);
    final after = await memory.load();
    expect(after!.status, BatchStatus.brouillon);
  });

  testWidgets(
    'premiere validation sans reponse : lot retrouve par son identifiant',
    (tester) async {
      // Le lot est créé avec l'identifiant proposé, puis la réponse se perd.
      final backend = MemoryBatchBackend()..loseResponse = true;
      await pump(
        tester,
        StudentBatchScreen(
          files: files.map((f) => XFile(f.path)).toList(),
          historyService: PrintHistoryService.withReader((_) async => null),
          batchService: BatchService(backend),
          draftStore: memory,
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('identifiant_0')),
        'ETU-0001',
      );
      await tester.enterText(
        find.byKey(const ValueKey('identifiant_1')),
        'ETU-0002',
      );
      await tester.pump();
      await tapAndSettle(tester, 'Verifier');
      await tapAndSettle(tester, 'Valider le lot');

      final requestedId = backend.batches.keys.single;
      expect(requestedId, matches(RegExp(r'^[A-Za-z0-9]{20}$')));
      expect(find.textContaining('Etat du lot : Controle'), findsOneWidget);
      expect(find.textContaining(requestedId), findsOneWidget);
      final after = await memory.load();
      expect(after!.batchId, requestedId);
    },
  );

  testWidgets(
    "Enregistrer : fenetre « Enregistrer sous », etat change seulement si enregistre",
    (tester) async {
      final pdf = File('${tempDir.path}/lot_prepare.pdf');
      await tester.runAsync(() => pdf.writeAsBytes([37, 80, 68, 70, 1, 2, 3]));
      final draft = StudentBatchDraft(
        sourcePaths: files.map((f) => f.path).toList(),
      );
      await memory.save(
        draft,
        batchId: 'lot-1',
        status: BatchStatus.pdfPrepare,
        pdfPath: pdf.path,
      );
      final saved = await memory.load();
      final backend = MemoryBatchBackend()
        ..batches['lot-1'] = {'status': 'pdf_prepare'};
      final picker = _FakeSavePicker();
      FilePicker.platform = picker;

      await pump(
        tester,
        StudentBatchScreen(
          saved: saved,
          historyService: _offlineHistory,
          batchService: BatchService(backend),
          draftStore: memory,
        ),
      );
      await settle(tester);

      // Hors ligne : la sortie ne peut pas être tracée, la fenêtre ne
      // s'ouvre même pas.
      picker.answer = '${tempDir.path}/interdit.pdf';
      backend.offline = true;
      await tapAndSettle(tester, 'Enregistrer');
      expect(picker.savedBytes, isNull);
      backend.offline = false;
      picker.answer = null;

      // L'utilisateur annule la fenêtre : le lot ne change pas, mais la
      // demande de sortie est déjà tracée.
      await tapAndSettle(tester, 'Enregistrer');
      expect(backend.exports, hasLength(1));
      expect(find.textContaining('Etat du lot : PDF prepare'), findsOneWidget);
      expect(backend.batches['lot-1']!['status'], 'pdf_prepare');

      // Il choisit un dossier : le PDF y est copié, le lot avance. (Sous
      // Android, c'est le système qui écrit le fichier à partir des octets ;
      // les tests tournent sur ordinateur, où l'app écrit elle-même.)
      final target = '${tempDir.path}/Telechargements_lot-1.pdf';
      picker.answer = target;
      await tester.tap(find.text('Enregistrer'));
      // Attend la fin de l'écriture réelle puis la transition (borné).
      final savedState = find.textContaining(
        'Etat du lot : Enregistre localement',
      );
      for (var i = 0; i < 50 && savedState.evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(savedState, findsOneWidget);
      expect(picker.savedBytes, [37, 80, 68, 70, 1, 2, 3]);
      expect(await tester.runAsync(() => File(target).readAsBytes()), [
        37,
        80,
        68,
        70,
        1,
        2,
        3,
      ]);
      expect(backend.batches['lot-1']!['status'], 'enregistre_local');
      expect(find.text('Enregistrer une copie'), findsOneWidget);
    },
  );
}
