// Opérations Firestore sur les lots, le journal d'impression et les
// duplications. Toutes les écritures sensibles passent ici (Admin SDK) :
// les règles Firestore les interdisent aux clients.

const { FieldValue, Timestamp } = require('firebase-admin/firestore');

const {
  STATUS,
  BatchError,
  normalizeItems,
  checkAgainstHistory,
  assertTransitionAllowed,
  planConfirmation,
  canClasserEtudiant,
  canClasserVisite,
} = require('./batches');

async function readProfile(tx, db, uid) {
  const snap = await tx.get(db.doc(`users/${uid}`));
  return snap.exists ? snap.data() : null;
}

async function readPrintCounts(tx, db, keys) {
  if (keys.length === 0) return {};
  const refs = keys.map((key) => db.doc(`cards/${key}`));
  const snaps = await tx.getAll(...refs);
  const counts = {};
  snaps.forEach((snap, i) => {
    counts[keys[i]] = snap.exists ? snap.data().printCount ?? 0 : 0;
  });
  return counts;
}

function statusEntry(status, uid, extra = {}) {
  // Horodatage serveur (FieldValue interdit dans un tableau).
  return { status, at: Timestamp.now(), byUid: uid, ...extra };
}

// Identifiant de lot proposé par le client (clé d'idempotence).
const BATCH_ID_RE = /^[A-Za-z0-9]{20}$/;

/**
 * brouillon (local ou serveur) -> contrôlé. Relit l'historique sur le
 * serveur : c'est cette lecture, et non celle du client, qui fait foi.
 *
 * Le client fournit l'identifiant du lot dès la première validation : si la
 * réponse se perd, une nouvelle tentative retrouve le même lot au lieu d'en
 * créer un second (le lot existant doit alors être en brouillon).
 */
async function submitBatch(db, callerUid, data) {
  const items = normalizeItems(data?.items);
  const keys = items.filter((i) => i.decision !== 'removed').map((i) => i.key);
  const requestedId = data?.batchId;
  if (requestedId !== undefined && requestedId !== null && !BATCH_ID_RE.test(requestedId)) {
    throw new BatchError('invalid-argument', 'Identifiant de lot invalide.');
  }

  return db.runTransaction(async (tx) => {
    const caller = await readProfile(tx, db, callerUid);
    if (!canClasserEtudiant(caller)) {
      throw new BatchError('permission-denied', "Votre role ne permet pas de classer des cartes d'etudiant.");
    }

    const ref = requestedId ? db.doc(`batches/${requestedId}`) : db.collection('batches').doc();
    let previous = null;
    if (requestedId) {
      const snap = await tx.get(ref);
      previous = snap.exists ? snap.data() : null;
      if (previous) {
        assertTransitionAllowed({ batch: previous, actorUid: callerUid, actor: caller, to: STATUS.CONTROLE });
      }
    }

    const checked = checkAgainstHistory(items, await readPrintCounts(tx, db, keys));
    const toPrint = checked.filter((i) => i.decision !== 'removed');
    const batch = {
      ownerUid: callerUid,
      ownerName: caller.username ?? 'Utilisateur',
      status: STATUS.CONTROLE,
      items: checked,
      cardCount: toPrint.length,
      reprintCount: toPrint.filter((i) => i.decision === 'reprint').length,
      removedCount: checked.length - toPrint.length,
      checkedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
      statusHistory: [
        ...(previous?.statusHistory ?? []),
        statusEntry(STATUS.CONTROLE, callerUid),
      ],
    };
    if (previous) {
      tx.update(ref, batch);
    } else {
      tx.set(ref, { ...batch, createdAt: FieldValue.serverTimestamp() });
    }
    return {
      batchId: ref.id,
      status: STATUS.CONTROLE,
      cardCount: batch.cardCount,
      reprintCount: batch.reprintCount,
    };
  });
}

/**
 * Transitions simples (hors confirmation) : retour en brouillon, PDF
 * préparé, enregistré localement, envoyé à l'imprimerie, annulé.
 */
async function transitionBatch(db, callerUid, data) {
  const to = data?.to;
  const allowedTargets = [
    STATUS.BROUILLON,
    STATUS.PDF_PREPARE,
    STATUS.ENREGISTRE_LOCAL,
    STATUS.ENVOYE_IMPRIMERIE,
    STATUS.ANNULE,
  ];
  if (!allowedTargets.includes(to)) {
    throw new BatchError('invalid-argument', 'Etat cible invalide.');
  }
  if (typeof data?.batchId !== 'string' || data.batchId.length === 0) {
    throw new BatchError('invalid-argument', 'Identifiant de lot requis.');
  }
  const extra = {};
  if (to === STATUS.PDF_PREPARE) {
    if (!/^[0-9a-f]{64}$/.test(data?.pdfSha256 ?? '')) {
      throw new BatchError('invalid-argument', 'Empreinte SHA-256 du PDF requise.');
    }
    extra.pdfSha256 = data.pdfSha256;
  }
  if (to === STATUS.ANNULE) {
    extra.cancelReason = String(data?.reason ?? '').trim().slice(0, 200);
  }

  const ref = db.doc(`batches/${data.batchId}`);
  return db.runTransaction(async (tx) => {
    const caller = await readProfile(tx, db, callerUid);
    const snap = await tx.get(ref);
    const batch = snap.exists ? snap.data() : null;
    assertTransitionAllowed({ batch, actorUid: callerUid, actor: caller, to });

    tx.update(ref, {
      status: to,
      ...extra,
      updatedAt: FieldValue.serverTimestamp(),
      statusHistory: FieldValue.arrayUnion(statusEntry(to, callerUid)),
    });
    return { batchId: ref.id, status: to };
  });
}

/**
 * Confirmation d'impression, atomique. Relit chaque carte dans la
 * transaction : si une carte a été imprimée entre le contrôle et la
 * confirmation (autre lot, autre opérateur), rien n'est marqué imprimé et
 * le lot revient en brouillon pour une nouvelle vérification.
 */
async function confirmBatch(db, callerUid, data) {
  if (typeof data?.batchId !== 'string' || data.batchId.length === 0) {
    throw new BatchError('invalid-argument', 'Identifiant de lot requis.');
  }
  const ref = db.doc(`batches/${data.batchId}`);

  return db.runTransaction(async (tx) => {
    const caller = await readProfile(tx, db, callerUid);
    const snap = await tx.get(ref);
    const batch = snap.exists ? snap.data() : null;
    assertTransitionAllowed({
      batch,
      actorUid: callerUid,
      actor: caller,
      to: STATUS.IMPRESSION_CONFIRMEE,
    });

    const keys = batch.items.filter((i) => i.decision !== 'removed').map((i) => i.key);
    const plan = planConfirmation(batch, await readPrintCounts(tx, db, keys));

    if (plan.conflicts.length > 0) {
      tx.update(ref, {
        status: STATUS.BROUILLON,
        lastConflict: { cards: plan.conflicts, at: Timestamp.now() },
        updatedAt: FieldValue.serverTimestamp(),
        statusHistory: FieldValue.arrayUnion(
          statusEntry(STATUS.BROUILLON, callerUid, { motif: 'conflit historique' }),
        ),
      });
      return { ok: false, status: STATUS.BROUILLON, conflicts: plan.conflicts };
    }

    const now = FieldValue.serverTimestamp();
    for (const print of plan.prints) {
      const cardRef = db.doc(`cards/${print.key}`);
      tx.set(
        cardRef,
        {
          idType: print.idType,
          printCount: print.printIndex,
          ...(print.printIndex === 1 ? { firstPrintedAt: now } : {}),
          lastPrintedAt: now,
          lastPrintedByUid: batch.ownerUid,
          lastPrintedByName: batch.ownerName,
          lastBatchId: ref.id,
          // Effacés après 4 mois par purgeRetention (voir retention.js).
          hasOperator: true,
        },
        { merge: true },
      );
      // create() échoue si l'événement existe déjà : pas de double écriture.
      tx.create(db.doc(`print_events/${ref.id}_${print.key}`), {
        batchId: ref.id,
        cardKey: print.key,
        idType: print.idType,
        value: print.value,
        kind: print.kind,
        reason: print.reason,
        printIndex: print.printIndex,
        operatorUid: batch.ownerUid,
        operatorName: batch.ownerName,
        confirmedByUid: callerUid,
        createdAt: now,
      });
    }

    const reprints = plan.prints.filter((p) => p.kind === 'reprint').length;
    tx.update(ref, {
      status: STATUS.IMPRESSION_CONFIRMEE,
      confirmedAt: now,
      confirmedByUid: callerUid,
      updatedAt: now,
      statusHistory: FieldValue.arrayUnion(
        statusEntry(STATUS.IMPRESSION_CONFIRMEE, callerUid),
      ),
    });
    tx.set(
      db.doc(`users/${batch.ownerUid}`),
      {
        stats: {
          impressionsConfirmees: FieldValue.increment(plan.prints.length),
          reimpressions: FieldValue.increment(reprints),
          lastActivityAt: now,
        },
      },
      { merge: true },
    );
    tx.create(db.collection('activity_feed').doc(), {
      userId: batch.ownerUid,
      username: batch.ownerName,
      action: 'Impression',
      details: `Lot ${ref.id} : ${plan.prints.length} carte(s) dont ${reprints} reimpression(s).`,
      count: plan.prints.length,
      timestamp: now,
    });

    return {
      ok: true,
      status: STATUS.IMPRESSION_CONFIRMEE,
      printed: plan.prints.length,
      reprints,
    };
  });
}

/**
 * « Classer carte de visite » : trace chaque duplication (rôle imprimerie
 * ou admin) dans un journal en ajout seul, avec compteur serveur.
 */
async function recordDuplication(db, callerUid, data) {
  const copies = data?.copies;
  if (!Number.isInteger(copies) || copies < 1 || copies > 30) {
    throw new BatchError('invalid-argument', 'Nombre de copies invalide (1 a 30).');
  }
  const eventRef = db.collection('duplication_events').doc();

  return db.runTransaction(async (tx) => {
    const caller = await readProfile(tx, db, callerUid);
    if (!canClasserVisite(caller)) {
      throw new BatchError('permission-denied', 'Votre role ne permet pas de dupliquer des cartes.');
    }
    const now = FieldValue.serverTimestamp();
    tx.create(eventRef, {
      operatorUid: callerUid,
      operatorName: caller.username ?? 'Utilisateur',
      copies,
      createdAt: now,
    });
    tx.update(db.doc(`users/${callerUid}`), {
      'stats.duplication': FieldValue.increment(copies),
      'stats.lastActivityAt': now,
    });
    tx.create(db.collection('activity_feed').doc(), {
      userId: callerUid,
      username: caller.username ?? 'Utilisateur',
      action: 'Duplication',
      details: `Generation de PDF avec ${copies} copies d'une carte.`,
      count: copies,
      timestamp: now,
    });
    return { eventId: eventRef.id };
  });
}

module.exports = { submitBatch, transitionBatch, confirmBatch, recordDuplication };
