// Offre, quota, suspension et listes bornées (sans Firebase).
import 'dart:io';

import 'package:card_manager/core/services/offer.dart';
import 'package:card_manager/screens/offer_banner.dart';
import 'package:card_manager/screens/offer_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 27, 12);
  Offer offer({
    int quota = 100,
    bool monthly = true,
    bool suspended = false,
    DateTime? endsAt,
  }) => Offer(
    plan: OfferPlan.atelier,
    quotaCards: quota,
    monthly: monthly,
    quotaId: 'offre-202612010000',
    endsAt: endsAt ?? DateTime.utc(2027, 6),
    suspended: suspended,
  );
  OfferStatus status(int used, [Offer? o]) =>
      OfferStatus(o ?? offer(), used, now);

  group('offre', () {
    test('enregistree puis relue a l\'identique', () {
      final saved = offer(monthly: false, suspended: true).toMap();
      expect(Offer.fromOrganisation(saved)!.toMap(), saved);
      expect(Offer.fromOrganisation({'name': 'A'}), isNull);
      expect(Offer.fromOrganisation(null), isNull);
    });

    test('memes formules et memes identifiants que firestore.rules', () {
      final rules = File('firestore.rules').readAsStringSync();
      final names = OfferPlan.values.map((p) => "'${p.name}'").join(', ');
      expect(rules, contains('d.plan in [$names]'));
      expect(Offer.newQuotaId(now), matches(RegExp(r'^offre-[0-9]{12}$')));
      expect(offer().usageId(now), 'mois-2026-12');
      expect(offer().usageId(DateTime.utc(2027, 1, 1)), 'mois-2027-1');
      expect(offer(monthly: false).usageId(now), 'offre-202612010000');
    });
  });

  group('ce qui reste permis', () {
    test('alerte a 80 %, blocage a 100 %', () {
      expect(status(79).level, OfferLevel.ok);
      expect(status(80).level, OfferLevel.warning);
      expect(status(99).newBatchRefusal, isNull);
      expect(status(100).level, OfferLevel.blocked);
      expect(status(100).newBatchRefusal, contains('100 sur 100'));
      // Les cartes de visite ne dépendent pas du volume.
      expect(status(100).closedReason, isNull);
    });

    test('suspension, echeance ou absence d\'offre : service ferme', () {
      expect(status(0, offer(suspended: true)).closedReason, contains('susp'));
      expect(
        status(0, offer(endsAt: DateTime.utc(2026, 12, 1))).closedReason,
        contains('01/12/2026'),
      );
      expect(OfferStatus(null, 0, now).level, OfferLevel.blocked);
      expect(
        status(0, offer(endsAt: DateTime.utc(2027, 1, 5))).level,
        OfferLevel.warning,
      );
    });

    test('un lot commence se termine toujours', () {
      final full = status(100);
      expect(full.resubmitRefusal(['a', 'b'], ['a', 'c']), isNull);
      expect(full.resubmitRefusal(['a'], ['a', 'b']), isNotNull);
      final closed = status(0, offer(suspended: true));
      expect(closed.resubmitRefusal(['a', 'b'], ['b']), isNull);
      expect(closed.resubmitRefusal(['a', 'b'], ['a', 'c']), isNotNull);
    });
  });

  group('affichage', () {
    Future<void> show(WidgetTester tester, Widget child) =>
        tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));

    testWidgets('menu : rien tant que tout va bien, toujours pour l\'admin', (
      tester,
    ) async {
      await show(tester, OfferNotice(status: status(10)));
      expect(find.byType(Text), findsNothing);
      await show(tester, OfferNotice(status: status(10), always: true));
      expect(find.textContaining('10 cartes sorties sur 100'), findsOneWidget);
      await show(tester, OfferNotice(status: status(85)));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await show(
        tester,
        OfferNotice(status: status(0, offer(suspended: true))),
      );
      expect(find.textContaining('Service suspendu'), findsOneWidget);
      expect(find.textContaining('peuvent être terminés'), findsOneWidget);
    });

    Future<Offer? Function()> openDialog(WidgetTester tester, Offer? o) async {
      Offer? result;
      await show(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showDialog<Offer>(
              context: context,
              builder: (_) => OfferDialog(name: 'A', offer: o, used: 12),
            ),
            child: const Text('ouvrir'),
          ),
        ),
      );
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      return () => result;
    }

    testWidgets('pack de plus : le volume augmente, le compteur continue', (
      tester,
    ) async {
      final o = offer(monthly: false);
      final result = await openDialog(tester, o);
      expect(find.textContaining('12 carte(s)'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '0');
      await tester.tap(find.text('Enregistrer'));
      await tester.pumpAndSettle();
      expect(result(), isNull);
      await tester.enterText(find.byType(TextFormField), '2000');
      await tester.tap(find.text('Enregistrer'));
      await tester.pumpAndSettle();
      expect(result()!.quotaCards, 2000);
      expect(result()!.quotaId, o.quotaId);
    });

    testWidgets('suspendre ne change rien d\'autre', (tester) async {
      final result = await openDialog(tester, offer());
      await tester.tap(find.text('Suspendre'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enregistrer'));
      await tester.pumpAndSettle();
      expect(result()!.toMap(), offer(suspended: true).toMap());
    });
  });

  test('toute liste lue par l\'application a une limite', () {
    final start = RegExp(
      r'(\b_?org\s*\.\s*(members|invitations|batches|cards|printEvents|'
      r'exportEvents|studentImages|duplicationEvents|reports|activityFeed|'
      r'offerEvents|usage)|_usersCollection|\b_events|\borganisations|'
      r'\bcollection)'
      r'\s*\.\s*(where|orderBy|limit|snapshots|get)\s*\(',
    );
    var lists = 0;
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final code = file.readAsStringSync();
      for (final match in start.allMatches(code)) {
        final chain = code.substring(match.start, code.indexOf(';', match.end));
        lists++;
        expect(chain, contains('.limit('), reason: '${file.path} : $chain');
      }
    }
    expect(lists, greaterThan(10));
  });
}
