import 'card_identifier.dart';
import 'card_text_parser.dart';
import 'print_history_service.dart';

export 'card_text_parser.dart' show DetectedCard;

// Brouillon d'un lot « Classer carte d'étudiant » : identification de chaque
// carte, résultat de l'historique central et décisions de réimpression.
// Logique pure (sans Firebase ni widgets) pour être testée unitairement.

enum HistoryStatus {
  /// Historique pas encore lu (ou identifiant modifié depuis la lecture).
  nonVerifie,

  /// Aucune impression connue sur le serveur.
  inedite,

  /// Au moins une impression connue sur le serveur.
  dejaImprimee,
}

enum CardDecision {
  /// Aucune décision : bloquant pour une carte déjà imprimée.
  aucune,

  /// La carte est retirée du lot (absente du PDF, tracée dans le lot).
  retirer,

  /// Réimpression assumée, avec motif obligatoire inscrit dans l'audit.
  reimprimer,
}

class BatchCard {
  /// Chemin de l'image ; mis à jour si le fichier est rangé dans le dossier
  /// « deja_imprimee » (carte déjà imprimée retirée du lot).
  String sourcePath;

  /// Matricule saisi (facultatif) ; vide = identifiant automatique.
  String identifierInput = '';

  /// Empreinte du fichier, calculée à l'import (identifiant de repli).
  CardIdentifier? fingerprint;

  /// Lecture automatique du texte de la carte (INE, émetteur, période).
  DetectedCard? detected;

  /// Identifiant automatique : INE lu sur la carte, sinon empreinte.
  CardIdentifier? get automaticIdentifier =>
      detected?.identifier ?? fingerprint;

  /// Identifiant retenu : matricule saisi s'il est valide, sinon INE lu,
  /// sinon empreinte.
  CardIdentifier? identifier;
  String? identifierError;
  HistoryStatus historyStatus = HistoryStatus.nonVerifie;
  PrintHistoryEntry? history;
  CardDecision decision = CardDecision.aucune;
  String reason = '';

  BatchCard(this.sourcePath);

  bool get isRemoved => decision == CardDecision.retirer;

  /// INE lu sur la carte, remplacé par un numéro saisi DIFFÉRENT : signalé à
  /// l'opérateur et tracé dans le lot. `null` s'il n'y a pas d'écart.
  String? get replacedReading {
    final read = detected;
    final typed = identifier?.value;
    if (read == null || typed == null || identifierInput.trim().isEmpty) {
      return null;
    }
    final full = read.identifier?.value;
    return typed == read.ine || typed == full ? null : full ?? read.ine;
  }

  /// Identifiant automatique remplacé par une saisie : son historique est
  /// vérifié aussi, sinon la carte passerait pour inédite.
  CardIdentifier? get replacedIdentifier {
    final automatic = automaticIdentifier;
    return automatic == identifier ? null : automatic;
  }
}

class StudentBatchDraft {
  final CardIdType idType;
  final List<BatchCard> cards;

  /// Doublons exacts (même fichier, même hash) écartés à l'import. Ce n'est
  /// PAS une protection contre les réimpressions : seul l'historique central
  /// en est une.
  final int exactDuplicatesRemoved;

  DateTime? checkedAt;

  StudentBatchDraft({
    required List<String> sourcePaths,
    this.idType = CardIdType.matricule,
    this.exactDuplicatesRemoved = 0,
  }) : cards = sourcePaths.map(BatchCard.new).toList();

  /// Empreinte du fichier (SHA-256 hexadécimal), calculée à l'import : elle
  /// devient l'identifiant si aucun matricule n'est saisi.
  void setFingerprint(int index, String sha256Hex) {
    final card = cards[index];
    card.fingerprint = CardIdentifier.fromFingerprint(sha256Hex);
    _applyAutomatic(card);
  }

  /// Résultat de la lecture du texte de la carte : son INE (avec émetteur et
  /// période) devient l'identifiant si aucun matricule n'est saisi.
  void setDetected(int index, DetectedCard? detected) {
    final card = cards[index];
    card.detected = detected;
    _applyAutomatic(card);
  }

  void _applyAutomatic(BatchCard card) {
    if (card.identifierInput.trim().isNotEmpty) return;
    final automatic = card.automaticIdentifier;
    if (automatic == card.identifier) return;
    card.identifier = automatic;
    _invalidate(card);
  }

  /// Saisie ou correction du matricule (facultatif) : invalide le contrôle
  /// de cette carte (historique et décision doivent être refaits). Vide =
  /// retour à l'identifiant automatique (empreinte).
  void setIdentifier(int index, String raw) {
    final card = cards[index];
    card.identifierInput = raw;
    card.identifierError = null;
    card.identifier = raw.trim().isEmpty
        ? card.automaticIdentifier
        : CardIdentifier.tryParse(
            idType,
            raw,
            onError: (message) => card.identifierError = message,
          );
    _invalidate(card);
  }

  void _invalidate(BatchCard card) {
    card.historyStatus = HistoryStatus.nonVerifie;
    card.history = null;
    if (card.decision != CardDecision.retirer) {
      card.decision = CardDecision.aucune;
      card.reason = '';
    }
    checkedAt = null;
  }

  /// Clés de l'historique à interroger (cartes identifiées, non retirées).
  List<String> get keysToCheck => [
    for (final card in cards)
      if (!card.isRemoved && card.identifier != null) ...[
        card.identifier!.key,
        ?card.replacedIdentifier?.key,
      ],
  ];

  /// Applique le résultat lu sur le serveur. Une clé absente du résultat
  /// laisse la carte « non vérifiée » (jamais « inédite » par défaut).
  void applyHistory(Map<String, PrintHistoryEntry?> results, DateTime now) {
    for (final card in cards) {
      final key = card.identifier?.key;
      if (key == null || !results.containsKey(key)) continue;
      final otherKey = card.replacedIdentifier?.key;
      if (otherKey != null && !results.containsKey(otherKey)) continue;
      var entry = results[key];
      if (entry == null || entry.printCount <= 0) {
        entry = results[otherKey] ?? entry;
      }
      card.history = entry;
      card.historyStatus = entry == null || entry.printCount <= 0
          ? HistoryStatus.inedite
          : HistoryStatus.dejaImprimee;
    }
    checkedAt = now;
  }

  /// Le serveur a signalé un historique modifié pour ces identifiants :
  /// leurs cartes redeviennent « non vérifiées » (décision à refaire).
  void invalidateHistory(Iterable<String> cardKeys) {
    final keys = cardKeys.toSet();
    for (final card in cards) {
      if (card.identifier == null || !keys.contains(card.identifier!.key)) {
        continue;
      }
      card.historyStatus = HistoryStatus.nonVerifie;
      card.history = null;
      if (card.decision != CardDecision.retirer) {
        card.decision = CardDecision.aucune;
        card.reason = '';
      }
    }
    checkedAt = null;
  }

  /// Enregistre une décision. Retourne un message d'erreur ou `null`.
  String? decide(int index, CardDecision decision, {String reason = ''}) {
    final card = cards[index];
    final trimmed = reason.trim();
    if (decision == CardDecision.reimprimer) {
      if (card.historyStatus != HistoryStatus.dejaImprimee) {
        return "Seule une carte deja imprimee peut etre marquee comme reimpression.";
      }
      if (trimmed.isEmpty) {
        return 'Le motif de reimpression est obligatoire.';
      }
    }
    card.decision = decision;
    card.reason = decision == CardDecision.reimprimer ? trimmed : '';
    return null;
  }

  /// Cartes déjà imprimées que l'opérateur a retirées du lot : leurs images
  /// sont rangées dans le dossier « deja_imprimee » avant la validation.
  List<BatchCard> get removedAlreadyPrinted => cards
      .where(
        (card) =>
            card.isRemoved && card.historyStatus == HistoryStatus.dejaImprimee,
      )
      .toList();

  /// Cartes qui figureront dans le PDF.
  List<BatchCard> get cardsToPrint =>
      cards.where((card) => !card.isRemoved).toList();

  int get reprintCount =>
      cards.where((card) => card.decision == CardDecision.reimprimer).length;

  /// Identifiants saisis plusieurs fois dans le lot (cartes non retirées).
  Set<CardIdentifier> get duplicateIdentifiers {
    final seen = <CardIdentifier>{};
    final duplicates = <CardIdentifier>{};
    for (final card in cardsToPrint) {
      final id = card.identifier;
      if (id != null && !seen.add(id)) duplicates.add(id);
    }
    return duplicates;
  }

  /// Raisons qui empêchent de continuer. Vide = le lot peut avancer.
  List<String> blockingIssues() {
    final issues = <String>[];
    final duplicates = duplicateIdentifiers;
    for (var i = 0; i < cards.length; i++) {
      final card = cards[i];
      if (card.isRemoved) continue;
      final label = 'Carte ${i + 1}';
      if (card.identifier == null) {
        issues.add(
          '$label : ${card.identifierError ?? 'identifiant manquant'}',
        );
        continue;
      }
      if (duplicates.contains(card.identifier)) {
        issues.add('$label : ${card.identifier} saisi plusieurs fois.');
      }
      switch (card.historyStatus) {
        case HistoryStatus.nonVerifie:
          issues.add('$label : historique non verifie.');
        case HistoryStatus.inedite:
          break;
        case HistoryStatus.dejaImprimee:
          if (card.decision == CardDecision.aucune) {
            issues.add(
              '$label : deja imprimee, retirez-la ou justifiez la reimpression.',
            );
          } else if (card.decision == CardDecision.reimprimer &&
              card.reason.isEmpty) {
            issues.add('$label : motif de reimpression manquant.');
          }
      }
    }
    if (cardsToPrint.isEmpty) issues.add('Aucune carte a imprimer.');
    return issues;
  }

  bool get canProceed => blockingIssues().isEmpty;
}
