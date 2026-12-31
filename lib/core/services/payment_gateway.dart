/// Paiement du péage de l'impression groupée.
///
/// Le fournisseur de mobile money (Orange Money, Moov Money…) n'est pas
/// encore choisi : seul [TestPaymentGateway] existe, qui ne débite rien.
/// Un vrai fournisseur devra confirmer le paiement côté serveur avant que
/// l'application ne libère le PDF (voir AGENTS.md, « Impression groupée »).
library;

/// Demande de paiement envoyée au fournisseur.
class PaymentRequest {
  const PaymentRequest({
    required this.reference,
    required this.amountFcfa,
    required this.description,
  });

  /// Référence de la commande (ex. `GRP-20261231-101500`).
  final String reference;
  final int amountFcfa;
  final String description;
}

enum PaymentOutcome { reussi, refuse, annule }

class PaymentResult {
  const PaymentResult._(this.outcome, {this.transactionId, this.message});

  const PaymentResult.reussi(String transactionId)
    : this._(PaymentOutcome.reussi, transactionId: transactionId);

  const PaymentResult.refuse(String message)
    : this._(PaymentOutcome.refuse, message: message);

  const PaymentResult.annule() : this._(PaymentOutcome.annule);

  final PaymentOutcome outcome;
  final String? transactionId;
  final String? message;

  bool get isSuccess => outcome == PaymentOutcome.reussi;
}

/// Interface commune aux moyens de paiement.
abstract class PaymentGateway {
  /// Vrai tant qu'aucun argent réel ne circule.
  bool get isTestMode;

  /// Nom affiché à l'utilisateur.
  String get label;

  /// [outcome] : choix de l'utilisateur dans l'écran de simulation, pour le
  /// mode test seulement ; un vrai fournisseur l'ignore.
  Future<PaymentResult> pay(
    PaymentRequest request, {
    PaymentOutcome? outcome,
  });
}

/// Paiement simulé : aucun compte, aucun débit, aucun appel réseau.
class TestPaymentGateway implements PaymentGateway {
  TestPaymentGateway({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  int _counter = 0;

  @override
  bool get isTestMode => true;

  @override
  String get label => 'Paiement de test (aucun débit)';

  @override
  Future<PaymentResult> pay(
    PaymentRequest request, {
    PaymentOutcome? outcome,
  }) async {
    if (request.amountFcfa <= 0) {
      return const PaymentResult.refuse('Montant invalide.');
    }
    final choice = outcome ?? PaymentOutcome.reussi;
    if (choice == PaymentOutcome.reussi) {
      _counter++;
      final stamp = _clock().millisecondsSinceEpoch;
      return PaymentResult.reussi('TEST-$stamp-$_counter');
    }
    return choice == PaymentOutcome.refuse
        ? const PaymentResult.refuse(
            'Paiement refusé (simulation) : solde insuffisant.',
          )
        : const PaymentResult.annule();
  }
}
