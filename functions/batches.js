// Règles métier des lots, sans accès Firestore (testables unitairement).

const { STATUS, canTransition, ADMIN_ON_OTHERS } = require('./batch_state');

const ID_TYPES = ['matricule', 'qr', 'barcode'];
const DECISIONS = ['new', 'reprint', 'removed', 'pending_approval'];
const MAX_ITEMS = 200; // 2 écritures par carte + 3 : sous la limite de 500 par transaction
const MAX_REASON = 200;
const IDENTIFIER_RE = /^[A-Z0-9][A-Z0-9./-]{2,31}$/;

// Identique à CardIdentifier.normalize / key côté Dart.
function normalizeValue(raw) {
  return String(raw ?? '').toUpperCase().replace(/\s+/g, '');
}

function cardKey(idType, value) {
  return `${idType}_${encodeURIComponent(value)}`;
}

// Droits : identiques à firestore.rules / role_policy.dart.
function canClasserEtudiant(profile) {
  return (
    profile?.status === 'active' && ['admin', 'user'].includes(profile?.role)
  );
}

function canClasserVisite(profile) {
  return (
    profile?.status === 'active' &&
    ['admin', 'imprimerie'].includes(profile?.role)
  );
}

function isAdmin(profile) {
  return profile?.status === 'active' && profile?.role === 'admin';
}

class BatchError extends Error {
  constructor(code, message, details) {
    super(message);
    this.code = code;
    this.details = details;
  }
}

/**
 * Valide et normalise les cartes envoyées par le client.
 * Retourne [{ key, idType, value, decision, reason }].
 */
function normalizeItems(rawItems) {
  if (!Array.isArray(rawItems) || rawItems.length === 0) {
    throw new BatchError('invalid-argument', 'Le lot ne contient aucune carte.');
  }
  if (rawItems.length > MAX_ITEMS) {
    throw new BatchError(
      'invalid-argument',
      `Un lot est limite a ${MAX_ITEMS} cartes.`,
    );
  }

  const seen = new Set();
  const items = rawItems.map((raw, index) => {
    const label = `Carte ${index + 1}`;
    const idType = raw?.idType;
    const value = normalizeValue(raw?.value);
    const decision = raw?.decision;
    const reason = String(raw?.reason ?? '').trim();

    if (!ID_TYPES.includes(idType)) {
      throw new BatchError('invalid-argument', `${label} : type d'identifiant inconnu.`);
    }
    if (!IDENTIFIER_RE.test(value)) {
      throw new BatchError('invalid-argument', `${label} : identifiant invalide.`);
    }
    if (!DECISIONS.includes(decision)) {
      throw new BatchError('invalid-argument', `${label} : decision inconnue.`);
    }
    if (decision === 'pending_approval') {
      throw new BatchError(
        'failed-precondition',
        `${label} : le circuit d'approbation administrateur n'est pas active.`,
      );
    }
    if (decision === 'reprint' && reason.length === 0) {
      throw new BatchError(
        'invalid-argument',
        `${label} : motif de reimpression obligatoire.`,
      );
    }
    if (reason.length > MAX_REASON) {
      throw new BatchError('invalid-argument', `${label} : motif trop long.`);
    }

    const key = cardKey(idType, value);
    if (decision !== 'removed') {
      if (seen.has(key)) {
        throw new BatchError('invalid-argument', `${label} : identifiant en double.`);
      }
      seen.add(key);
    }
    return {
      key,
      idType,
      value,
      decision,
      reason: decision === 'reprint' ? reason : '',
    };
  });

  if (!items.some((item) => item.decision !== 'removed')) {
    throw new BatchError('invalid-argument', 'Aucune carte a imprimer.');
  }
  return items;
}

/**
 * Confronte les décisions à l'historique LU SUR LE SERVEUR.
 * `printCounts` : { [key]: nombre d'impressions connues }.
 * Retourne les cartes avec `printCountAtCheck`, ou lève une erreur listant
 * les cartes à revoir (déjà imprimées sans décision, ou décision incohérente).
 */
function checkAgainstHistory(items, printCounts) {
  const conflicts = [];
  const checked = items.map((item) => {
    const printCountAtCheck = printCounts[item.key] ?? 0;
    if (item.decision === 'new' && printCountAtCheck > 0) {
      conflicts.push(item.value);
    }
    if (item.decision === 'reprint' && printCountAtCheck === 0) {
      conflicts.push(item.value);
    }
    return { ...item, printCountAtCheck };
  });
  if (conflicts.length > 0) {
    throw new BatchError(
      'failed-precondition',
      "L'historique a change pour certaines cartes : verifiez-le a nouveau.",
      { conflicts },
    );
  }
  return checked;
}

/**
 * Vérifie qu'un acteur peut faire passer un lot à l'état `to`.
 */
function assertTransitionAllowed({ batch, actorUid, actor, to }) {
  if (!batch) {
    throw new BatchError('not-found', 'Lot introuvable.');
  }
  const isOwner = batch.ownerUid === actorUid;
  const allowed =
    (isOwner && canClasserEtudiant(actor)) ||
    (isAdmin(actor) && ADMIN_ON_OTHERS.includes(to));
  if (!allowed) {
    throw new BatchError(
      'permission-denied',
      "Vous n'avez pas le droit de modifier ce lot.",
    );
  }
  if (!canTransition(batch.status, to)) {
    throw new BatchError(
      'failed-precondition',
      `Transition refusee : ${batch.status} -> ${to}.`,
    );
  }
}

/**
 * Prépare la confirmation d'impression. `printCounts` est relu dans la
 * transaction : si une carte a été imprimée entre-temps (par un autre lot),
 * la confirmation est refusée et les cartes en conflit sont renvoyées.
 */
function planConfirmation(batch, printCounts) {
  const toPrint = batch.items.filter((item) => item.decision !== 'removed');
  const conflicts = toPrint
    .filter((item) => (printCounts[item.key] ?? 0) !== item.printCountAtCheck)
    .map((item) => item.value);
  if (conflicts.length > 0) return { conflicts };

  return {
    conflicts: [],
    prints: toPrint.map((item) => ({
      ...item,
      printIndex: item.printCountAtCheck + 1,
      kind: item.printCountAtCheck > 0 ? 'reprint' : 'print',
    })),
  };
}

module.exports = {
  STATUS,
  MAX_ITEMS,
  BatchError,
  normalizeItems,
  checkAgainstHistory,
  assertTransitionAllowed,
  planConfirmation,
  canClasserEtudiant,
  canClasserVisite,
  isAdmin,
  cardKey,
  normalizeValue,
};
