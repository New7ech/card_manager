import 'package:cross_file/cross_file.dart';

/// Tarif de l'impression groupée des étudiants : un péage par carte, payé
/// avant tout enregistrement, export ou partage du PDF.
class GroupPrintPricing {
  GroupPrintPricing._();

  /// Prix d'une carte, en francs CFA (FCFA).
  static const int pricePerCardFcfa = 125;

  /// Montant à payer pour [cardCount] cartes.
  static int totalFcfa(int cardCount) => cardCount * pricePerCardFcfa;

  /// « 1 250 FCFA » : montant lisible, espaces entre les milliers.
  static String format(int amountFcfa) {
    final digits = amountFcfa.abs().toString();
    final buffer = StringBuffer(amountFcfa < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(' ');
      buffer.write(digits[i]);
    }
    return '$buffer FCFA';
  }
}

/// États d'une commande groupée. Le PDF n'existe qu'à l'état [payee].
enum GroupPrintStatus {
  /// Le groupe ajoute ou retire des cartes.
  collecte,

  /// Paiement lancé : la liste des cartes est figée.
  paiementEnCours,

  /// Paiement reçu : le PDF peut être produit, enregistré et partagé.
  payee,
}

/// Une carte du groupe : le fichier (photo ou PDF) et son empreinte SHA-256,
/// qui repère les doublons (même fichier envoyé deux fois).
class GroupPrintCard {
  const GroupPrintCard({required this.file, required this.fingerprint});

  final XFile file;
  final String fingerprint;

  String get name => file.name;
}

/// Résultat d'un ajout : cartes retenues et doublons écartés.
class GroupPrintAddResult {
  const GroupPrintAddResult({required this.added, required this.duplicates});

  final int added;
  final int duplicates;
}

/// Commande d'impression groupée d'un groupe d'étudiants (Dart pur, sans
/// Firebase). Elle reste sur le téléphone du responsable du groupe.
class GroupPrintOrder {
  GroupPrintOrder({required this.reference});

  /// Référence de la commande, reprise dans le paiement et dans le PDF.
  final String reference;

  final List<GroupPrintCard> _cards = [];
  GroupPrintStatus _status = GroupPrintStatus.collecte;
  String? _transactionId;
  bool _testPayment = false;
  int? _paidAmountFcfa;

  List<GroupPrintCard> get cards => List.unmodifiable(_cards);
  int get cardCount => _cards.length;
  GroupPrintStatus get status => _status;
  bool get isPaid => _status == GroupPrintStatus.payee;

  /// Identifiant du paiement reçu (null avant paiement).
  String? get transactionId => _transactionId;

  /// Vrai si le paiement reçu est une simulation (mode test).
  bool get paidInTestMode => _testPayment;

  /// Montant réellement payé, figé au paiement.
  int? get paidAmountFcfa => _paidAmountFcfa;

  /// Montant dû pour les cartes actuelles.
  int get totalFcfa => GroupPrintPricing.totalFcfa(_cards.length);

  bool get canEditCards => _status == GroupPrintStatus.collecte;
  bool get canPay => _status == GroupPrintStatus.collecte && _cards.isNotEmpty;

  /// Le PDF ne peut être produit, enregistré ou partagé qu'après paiement.
  bool get canDeliverPdf => isPaid;

  static String newReference(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'GRP-${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  /// Ajoute des cartes ; un fichier déjà présent (même empreinte) est écarté.
  GroupPrintAddResult addCards(Iterable<GroupPrintCard> cards) {
    _requireEditable();
    final known = _cards.map((c) => c.fingerprint).toSet();
    var added = 0;
    var duplicates = 0;
    for (final card in cards) {
      if (known.add(card.fingerprint)) {
        _cards.add(card);
        added++;
      } else {
        duplicates++;
      }
    }
    return GroupPrintAddResult(added: added, duplicates: duplicates);
  }

  void removeCard(String fingerprint) {
    _requireEditable();
    _cards.removeWhere((c) => c.fingerprint == fingerprint);
  }

  /// Fige la liste et le montant le temps du paiement.
  void startPayment() {
    if (!canPay) {
      throw StateError('Aucune carte à payer, ou paiement déjà lancé.');
    }
    _status = GroupPrintStatus.paiementEnCours;
  }

  /// Paiement refusé ou annulé : le groupe peut corriger la liste et réessayer.
  void cancelPayment() {
    if (_status != GroupPrintStatus.paiementEnCours) {
      throw StateError('Aucun paiement en cours.');
    }
    _status = GroupPrintStatus.collecte;
  }

  /// Paiement reçu pour exactement le montant dû.
  void markPaid({
    required String transactionId,
    required int amountFcfa,
    required bool testMode,
  }) {
    if (_status != GroupPrintStatus.paiementEnCours) {
      throw StateError('Aucun paiement en cours.');
    }
    if (amountFcfa != totalFcfa) {
      throw StateError(
        'Montant reçu ($amountFcfa FCFA) différent du montant dû '
        '($totalFcfa FCFA).',
      );
    }
    _transactionId = transactionId;
    _paidAmountFcfa = amountFcfa;
    _testPayment = testMode;
    _status = GroupPrintStatus.payee;
  }

  /// Mention de traçabilité gardée dans les propriétés du PDF.
  String traceInfo() {
    final mode = _testPayment ? ' (paiement test)' : '';
    return 'Impression groupee $reference - $cardCount cartes - '
        '${_paidAmountFcfa ?? totalFcfa} FCFA - paiement '
        '${_transactionId ?? 'non recu'}$mode';
  }

  void _requireEditable() {
    if (!canEditCards) {
      throw StateError(
        'Liste figée : le paiement est lancé ou déjà reçu.',
      );
    }
  }
}
