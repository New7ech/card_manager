// Reçus de l'impression groupée gardés sur l'appareil (dossier temporaire,
// données fictives).
import 'dart:io';

import 'package:card_manager/core/services/group_print_receipts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late DateTime now;
  late GroupPrintReceiptStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recus_');
    now = DateTime(2026, 12, 31, 10);
    store = GroupPrintReceiptStore(() async => dir, clock: () => now);
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  Future<GroupPrintReceipt?> save(String reference) => store.save(
    reference: reference,
    cardCount: 7,
    amountFcfa: 875,
    transactionId: 'TEST-1',
    testMode: true,
    pdfBytes: [37, 80, 68, 70],
  );

  test('PDF et recu gardes, retrouves par un nouvel ecran', () async {
    final saved = await save('GRP-20261231-100000');
    expect(saved, isNotNull);
    final again = GroupPrintReceiptStore(() async => dir, clock: () => now);
    final receipts = await again.list();
    expect(receipts, hasLength(1));
    expect(receipts.single.reference, 'GRP-20261231-100000');
    expect(receipts.single.amountFcfa, 875);
    expect(receipts.single.testMode, isTrue);
    expect(await again.readPdf(receipts.single), [37, 80, 68, 70]);
  });

  test('du plus recent au plus ancien', () async {
    await save('GRP-A');
    now = now.add(const Duration(hours: 1));
    await save('GRP-B');
    expect((await store.list()).map((r) => r.reference), ['GRP-B', 'GRP-A']);
  });

  test('retire par le groupe : PDF efface', () async {
    final saved = (await save('GRP-A'))!;
    await store.delete(saved);
    expect(await store.list(), isEmpty);
    expect(File(saved.pdfPath).existsSync(), isFalse);
  });

  test('efface apres 30 jours', () async {
    final saved = (await save('GRP-A'))!;
    now = now.add(const Duration(days: 31));
    expect(await store.list(), isEmpty);
    expect(File(saved.pdfPath).existsSync(), isFalse);
  });

  test('PDF disparu : recu ignore ; PDF sans recu : efface', () async {
    final saved = (await save('GRP-A'))!;
    await File(saved.pdfPath).delete();
    final orphan = await File(
      '${dir.path}/impression_groupee/GRP-ORPHELIN.pdf',
    ).writeAsBytes([1]);
    expect(await store.list(), isEmpty);
    expect(orphan.existsSync(), isFalse);
  });
}
