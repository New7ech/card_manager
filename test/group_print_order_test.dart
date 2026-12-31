// Impression groupée des étudiants : tarif, doublons et péage avant le PDF
// (Dart pur, sans Firebase).
import 'dart:convert';

import 'package:card_manager/core/services/group_print_order.dart';
import 'package:card_manager/core/services/payment_gateway.dart';
import 'package:cross_file/cross_file.dart';
import 'package:flutter_test/flutter_test.dart';

GroupPrintCard _card(String name, [String? fingerprint]) => GroupPrintCard(
  file: XFile.fromData(utf8.encode(name), name: name),
  fingerprint: fingerprint ?? 'empreinte-$name',
);

GroupPrintOrder _orderWith(int count) => GroupPrintOrder(reference: 'GRP-TEST')
  ..addCards([for (var i = 1; i <= count; i++) _card('carte_$i.jpg')]);

void main() {
  group('tarif', () {
    test('125 FCFA par carte : 7 cartes = 875 FCFA', () {
      expect(GroupPrintPricing.pricePerCardFcfa, 125);
      expect(GroupPrintPricing.totalFcfa(7), 875);
      expect(GroupPrintPricing.totalFcfa(10), 1250);
      expect(_orderWith(7).totalFcfa, 875);
    });

    test('montant lisible avec espaces entre les milliers', () {
      expect(GroupPrintPricing.format(125), '125 FCFA');
      expect(GroupPrintPricing.format(1250), '1 250 FCFA');
      expect(GroupPrintPricing.format(1250000), '1 250 000 FCFA');
    });
  });

  test('doublons ecartes (meme empreinte)', () {
    final order = GroupPrintOrder(reference: 'GRP-TEST');
    final first = order.addCards([_card('a.jpg', 'x'), _card('b.jpg', 'y')]);
    expect(first.added, 2);
    final second = order.addCards([_card('a_copie.jpg', 'x'), _card('c.jpg')]);
    expect(second.added, 1);
    expect(second.duplicates, 1);
    expect(order.cardCount, 3);
    expect(order.totalFcfa, 375);
  });

  test('pas de PDF avant paiement ; liste figee pendant et apres', () {
    final order = _orderWith(7);
    expect(order.canDeliverPdf, isFalse);
    expect(order.canPay, isTrue);

    order.startPayment();
    expect(order.canDeliverPdf, isFalse);
    expect(() => order.addCards([_card('tard.jpg')]), throwsStateError);
    expect(() => order.removeCard('empreinte-carte_1.jpg'), throwsStateError);

    order.markPaid(transactionId: 'TEST-1', amountFcfa: 875, testMode: true);
    expect(order.isPaid, isTrue);
    expect(order.canDeliverPdf, isTrue);
    expect(order.paidInTestMode, isTrue);
    expect(order.paidAmountFcfa, 875);
    expect(() => order.addCards([_card('tard.jpg')]), throwsStateError);
    expect(order.traceInfo(), contains('GRP-TEST - 7 cartes - 875 FCFA'));
    expect(order.traceInfo(), contains('paiement test'));
  });

  test('paiement refuse : retour a la collecte, toujours pas de PDF', () {
    final order = _orderWith(3)..startPayment();
    order.cancelPayment();
    expect(order.status, GroupPrintStatus.collecte);
    expect(order.canDeliverPdf, isFalse);
    order.removeCard('empreinte-carte_3.jpg');
    expect(order.totalFcfa, 250);
  });

  test('montant recu different du montant du : refuse', () {
    final order = _orderWith(7)..startPayment();
    expect(
      () => order.markPaid(
        transactionId: 'TEST-1',
        amountFcfa: 750,
        testMode: true,
      ),
      throwsStateError,
    );
    expect(order.canDeliverPdf, isFalse);
  });

  test('aucune carte : rien a payer', () {
    final order = GroupPrintOrder(reference: 'GRP-TEST');
    expect(order.canPay, isFalse);
    expect(order.startPayment, throwsStateError);
  });

  test('reference lisible a partir de la date', () {
    expect(
      GroupPrintOrder.newReference(DateTime(2026, 12, 31, 9, 5, 7)),
      'GRP-20261231-090507',
    );
  });

  group('paiement de test', () {
    const request = PaymentRequest(
      reference: 'GRP-TEST',
      amountFcfa: 875,
      description: '7 cartes',
    );

    test('mode test : aucun debit, recu marque TEST', () async {
      final gateway = TestPaymentGateway(clock: () => DateTime(2026, 12, 31));
      expect(gateway.isTestMode, isTrue);
      final result = await gateway.pay(request);
      expect(result.isSuccess, isTrue);
      expect(result.transactionId, startsWith('TEST-'));
    });

    test('refus et annulation simules', () async {
      final gateway = TestPaymentGateway();
      final refused = await gateway.pay(
        request,
        outcome: PaymentOutcome.refuse,
      );
      expect(refused.isSuccess, isFalse);
      expect(refused.message, isNotNull);
      final cancelled = await gateway.pay(
        request,
        outcome: PaymentOutcome.annule,
      );
      expect(cancelled.outcome, PaymentOutcome.annule);
    });

    test('montant nul refuse', () async {
      final result = await TestPaymentGateway().pay(
        const PaymentRequest(reference: 'x', amountFcfa: 0, description: ''),
      );
      expect(result.isSuccess, isFalse);
    });
  });
}
