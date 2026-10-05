// Cycle de vie d'un lot de cartes d'étudiant. Miroir exact des fonctions
// simpleMove / confirmChunkOk de firestore.rules (les règles font foi) :
// toute modification doit être reportée des deux côtés.

enum BatchStatus {
  brouillon('brouillon', 'Brouillon'),
  controle('controle', 'Controle'),
  pdfPrepare('pdf_prepare', 'PDF prepare'),
  enregistreLocal('enregistre_local', 'Enregistre localement'),
  envoyeImprimerie('envoye_imprimerie', "Envoye a l'imprimerie"),
  confirmationEnCours('confirmation_en_cours', 'Confirmation en cours'),
  impressionConfirmee('impression_confirmee', 'Impression confirmee'),
  annule('annule', 'Annule');

  final String value;
  final String label;

  const BatchStatus(this.value, this.label);

  static BatchStatus? tryParse(String? raw) {
    for (final status in BatchStatus.values) {
      if (status.value == raw) return status;
    }
    return null;
  }

  bool get isTerminal =>
      this == BatchStatus.impressionConfirmee || this == BatchStatus.annule;
}

class BatchStateMachine {
  BatchStateMachine._();

  /// Transitions autorisées.
  /// - « enregistré / envoyé » -> brouillon : conflit d'historique détecté
  ///   avant toute confirmation (le lot doit être revérifié).
  /// - « confirmation en cours » : lot confirmé par paquets (limite des
  ///   règles Firestore) ; il ne peut plus être annulé, seulement terminé.
  static const Map<BatchStatus, Set<BatchStatus>> transitions = {
    BatchStatus.brouillon: {BatchStatus.controle, BatchStatus.annule},
    BatchStatus.controle: {
      BatchStatus.brouillon,
      BatchStatus.pdfPrepare,
      BatchStatus.annule,
    },
    BatchStatus.pdfPrepare: {
      BatchStatus.enregistreLocal,
      BatchStatus.envoyeImprimerie,
      BatchStatus.annule,
    },
    BatchStatus.enregistreLocal: {
      BatchStatus.confirmationEnCours,
      BatchStatus.impressionConfirmee,
      BatchStatus.brouillon,
      BatchStatus.annule,
    },
    BatchStatus.envoyeImprimerie: {
      BatchStatus.confirmationEnCours,
      BatchStatus.impressionConfirmee,
      BatchStatus.brouillon,
      BatchStatus.annule,
    },
    BatchStatus.confirmationEnCours: {BatchStatus.impressionConfirmee},
    BatchStatus.impressionConfirmee: {},
    BatchStatus.annule: {},
  };

  static bool canTransition(BatchStatus from, BatchStatus to) =>
      transitions[from]!.contains(to);

  /// États depuis lesquels la confirmation (paquet suivant) est possible.
  static bool canConfirm(BatchStatus status) =>
      canTransition(status, BatchStatus.impressionConfirmee);
}
