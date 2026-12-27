// Écritures de lots identiques à celles de l'application (batch_backend.dart).
const firebase = require('firebase/compat/app');
require('firebase/compat/firestore');

const ST = () => firebase.firestore.FieldValue.serverTimestamp();
const inDays = (n) => firebase.firestore.Timestamp.fromMillis(Date.now() + n * 24 * 3600 * 1000);
// Durées par défaut des règles : journaux 120 jours, cartes 365 jours.
const JOURNAL_END = () => inDays(120);
const CARD_END = () => inDays(365);
/** Offre en cours, comme le super-admin l'enregistre. */
const offer = (extra = {}) => ({
  plan: 'atelier', quotaCards: 2500, quotaMode: 'mois', quotaId: 'offre-202612010000',
  offerEndsAt: inDays(300), suspended: false, ...extra,
});
const usageIdOf = (org, date = new Date()) => (org.quotaMode === 'total'
  ? org.quotaId
  : `mois-${date.getUTCFullYear()}-${date.getUTCMonth() + 1}`);
const key = (value) => `matricule_${encodeURIComponent(value)}`;

let counter = 0;
function newBatchId() {
  counter++;
  return `Lot${String(counter).padStart(4, '0')}${'x'.repeat(13)}`.slice(0, 20);
}

/** Document de lot tel que l'application le crée (validation). */
function batchDoc(uid, ownerName, items) {
  const toPrint = items.filter((i) => i.decision !== 'removed');
  const reasons = {};
  for (const i of items) if (i.decision === 'reprint') reasons[key(i.value)] = i.reason;
  return {
    ownerUid: uid,
    ownerName,
    status: 'controle',
    items: items.map((i) => ({
      key: key(i.value),
      idType: 'matricule',
      value: i.value,
      decision: i.decision,
      reason: i.reason ?? '',
      printCountAtCheck: i.at ?? 0,
    })),
    itemKeys: toPrint.map((i) => key(i.value)),
    reasons,
    cardCount: toPrint.length,
    reprintCount: Object.keys(reasons).length,
    removedCount: items.length - toPrint.length,
    confirmedKeys: [],
    confirmedCount: 0,
    mismatchCount: 0,
    exportCount: 0,
    exportedKeys: [],
    exportedSha256: '',
    toReview: false,
    lateReasons: false,
    approvals: {},
    refusals: {},
    expireAt: JOURNAL_END(),
    cardsExpireAt: CARD_END(),
    createdAt: ST(),
    updatedAt: ST(),
  };
}

const newCards = (...values) => values.map((value) => ({ value, decision: 'new' }));

/**
 * Un paquet de confirmation, comme BatchService le fait : relit le lot et
 * les cartes dans la transaction, écrit carte + événement par carte, puis
 * le lot (et le rapport d'audit au dernier paquet).
 */
async function confirmChunk(client, actorUid, batchId, options = {}) {
  const { size = 6, skipEvent, skipCard, skipReport } = options;
  return client.runTransaction(async (tx) => {
    const batchRef = client.doc(`batches/${batchId}`);
    const b = (await tx.get(batchRef)).data();
    const pending = b.itemKeys.filter((k) => !b.confirmedKeys.includes(k)).slice(0, size);
    const snaps = await Promise.all(pending.map((k) => tx.get(client.doc(`cards/${k}`))));
    const confirmedKeys = [...b.confirmedKeys, ...pending];
    const complete = confirmedKeys.length === b.cardCount;

    pending.forEach((k, i) => {
      const snap = snaps[i];
      const beforeCount = snap.exists ? snap.data().printCount : 0;
      const reprint = beforeCount > 0;
      const item = b.items.find((it) => it.key === k);
      const first = snap.exists ? snap.data().firstPrintedAt : undefined;
      if (!skipCard) {
        tx.set(client.doc(`cards/${k}`), {
          idType: 'matricule',
          printCount: beforeCount + 1,
          ...(snap.exists ? (first ? { firstPrintedAt: first } : {}) : { firstPrintedAt: ST() }),
          lastPrintedAt: ST(),
          lastPrintedByUid: b.ownerUid,
          lastPrintedByName: b.ownerName,
          lastBatchId: batchId,
          hasOperator: true,
          expireAt: b.cardsExpireAt,
        });
      }
      if (!skipEvent) {
        tx.set(client.doc(`print_events/${batchId}_${k}`), {
          batchId,
          cardKey: k,
          idType: 'matricule',
          value: item.value,
          kind: reprint ? 'reprint' : 'print',
          reason: reprint ? b.reasons[k] ?? '' : '',
          printIndex: beforeCount + 1,
          operatorUid: b.ownerUid,
          operatorName: b.ownerName,
          confirmedByUid: actorUid,
          createdAt: ST(),
          expireAt: b.expireAt,
        });
      }
    });

    const update = {
      confirmedKeys,
      confirmedCount: confirmedKeys.length,
      status: complete ? 'impression_confirmee' : 'confirmation_en_cours',
      updatedAt: ST(),
    };
    if (complete) {
      update.confirmedAt = ST();
      update.confirmedByUid = actorUid;
      update.toReview = !(b.exportedKeys.every((k) => confirmedKeys.includes(k))
        && !b.lateReasons && b.mismatchCount === 0);
      if (!skipReport) {
        tx.set(client.doc(`reports/${batchId}_audit`), {
          batchId,
          kind: 'audit',
          ownerUid: b.ownerUid,
          ownerName: b.ownerName,
          createdByUid: actorUid,
          createdAt: ST(),
          seenBy: [],
          expireAt: b.expireAt,
        });
      }
    }
    tx.update(batchRef, update);
    return complete;
  });
}

/** Sortie du PDF, comme FirestoreBatchBackend.recordExport. */
async function recordExport(client, uid, batchId, options = {}) {
  const { channel = 'partage', batchPatch = {}, eventPatch = {}, skipEvent, skipUsage, usagePatch = {}, usageId } = options;
  return client.runTransaction(async (tx) => {
    const ref = client.doc(`batches/${batchId}`);
    const b = (await tx.get(ref)).data();
    const event = client.collection('export_events').doc();
    const fresh = b.itemKeys.filter((k) => !b.exportedKeys.includes(k)).length;
    let period = null;
    if (fresh > 0) {
      period = usageId ?? usageIdOf((await tx.get(client.org)).data());
      const usage = client.doc(`usage/${period}`);
      const exported = (await tx.get(usage)).data()?.exported ?? 0;
      if (!skipUsage) {
        tx.set(usage, {
          exported: exported + fresh, lastBatchId: batchId, lastExportId: event.id, updatedAt: ST(),
          ...usagePatch,
        });
      }
    }
    if (!skipEvent) {
      tx.set(event, {
        batchId, operatorUid: uid, operatorName: b.ownerName, channel,
        cardCount: b.cardCount, pdfSha256: b.pdfSha256, createdAt: ST(),
        expireAt: b.expireAt, ...eventPatch,
      });
    }
    tx.update(ref, {
      exportCount: b.exportCount + 1,
      exportedKeys: [...new Set([...b.exportedKeys, ...b.itemKeys])],
      exportedSha256: b.pdfSha256,
      lastExportId: event.id,
      lastExportedAt: ST(),
      toReview: true,
      ...(period ? { usageId: period } : {}),
      updatedAt: ST(),
      ...batchPatch,
    });
  });
}

/** Action d'administration avec sa trace, comme AuthService.runAdminAction. */
async function adminAction(client, uid, username, path, action, refId, data, logPatch = {}) {
  const log = client.collection('activity_feed').doc();
  const write = client.batch();
  write.update(client.doc(path), { ...data, updatedAt: ST(), adminLogId: log.id });
  write.set(log, {
    userId: uid, username, action, details: 'Test', count: null, timestamp: ST(), refId,
    expireAt: JOURNAL_END(), ...logPatch,
  });
  return write.commit();
}

module.exports = { offer, usageIdOf, inDays, JOURNAL_END, CARD_END, recordExport, adminAction, ST, key, newBatchId, batchDoc, newCards, confirmChunk };
