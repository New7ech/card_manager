// Cycle de vie d'un lot de cartes d'étudiant. Miroir exact de
// lib/core/services/batch_state.dart : toute modification doit être reportée.

const STATUS = Object.freeze({
  BROUILLON: 'brouillon',
  CONTROLE: 'controle',
  PDF_PREPARE: 'pdf_prepare',
  ENREGISTRE_LOCAL: 'enregistre_local',
  ENVOYE_IMPRIMERIE: 'envoye_imprimerie',
  IMPRESSION_CONFIRMEE: 'impression_confirmee',
  ANNULE: 'annule',
});

// Transitions autorisées. Toute autre transition est refusée.
const TRANSITIONS = Object.freeze({
  [STATUS.BROUILLON]: [STATUS.CONTROLE, STATUS.ANNULE],
  [STATUS.CONTROLE]: [STATUS.BROUILLON, STATUS.PDF_PREPARE, STATUS.ANNULE],
  [STATUS.PDF_PREPARE]: [
    STATUS.ENREGISTRE_LOCAL,
    STATUS.ENVOYE_IMPRIMERIE,
    STATUS.ANNULE,
  ],
  [STATUS.ENREGISTRE_LOCAL]: [STATUS.IMPRESSION_CONFIRMEE, STATUS.ANNULE],
  [STATUS.ENVOYE_IMPRIMERIE]: [STATUS.IMPRESSION_CONFIRMEE, STATUS.ANNULE],
  [STATUS.IMPRESSION_CONFIRMEE]: [],
  [STATUS.ANNULE]: [],
});

function canTransition(from, to) {
  return (TRANSITIONS[from] ?? []).includes(to);
}

// Transitions qu'un administrateur peut déclencher sur le lot d'un autre.
// Les autres sont réservées au propriétaire du lot.
const ADMIN_ON_OTHERS = Object.freeze([
  STATUS.IMPRESSION_CONFIRMEE,
  STATUS.ANNULE,
]);

module.exports = { STATUS, TRANSITIONS, canTransition, ADMIN_ON_OTHERS };
