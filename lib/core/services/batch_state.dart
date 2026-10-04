// Cycle de vie d'un lot de cartes d'étudiant. Miroir exact de
// functions/batch_state.js (le serveur fait foi) : toute modification doit
// être reportée des deux côtés.

enum BatchStatus {
  brouillon('brouillon', 'Brouillon'),
  controle('controle', 'Controle'),
  pdfPrepare('pdf_prepare', 'PDF prepare'),
  enregistreLocal('enregistre_local', 'Enregistre localement'),
  envoyeImprimerie('envoye_imprimerie', "Envoye a l'imprimerie"),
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
      BatchStatus.impressionConfirmee,
      BatchStatus.annule,
    },
    BatchStatus.envoyeImprimerie: {
      BatchStatus.impressionConfirmee,
      BatchStatus.annule,
    },
    BatchStatus.impressionConfirmee: {},
    BatchStatus.annule: {},
  };

  static bool canTransition(BatchStatus from, BatchStatus to) =>
      transitions[from]!.contains(to);
}
