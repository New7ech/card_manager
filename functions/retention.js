// Rétention des données (décision : 4 mois).
// - Purgés après 4 mois : lots, événements d'impression et de duplication,
//   envois de rapports, flux d'activité (noms d'opérateurs, motifs).
// - Conservé sans limite, sous forme minimale : pour chaque carte,
//   l'identifiant, le nombre d'impressions et les dates de première et
//   dernière impression (afin de toujours détecter une réimpression).
//   L'opérateur et le lot de la dernière impression sont effacés.

const { FieldValue, Timestamp } = require('firebase-admin/firestore');

const RETENTION_DAYS = 120;
const PAGE = 300;

function retentionCutoff(nowMs) {
  return Timestamp.fromMillis(nowMs - RETENTION_DAYS * 24 * 60 * 60 * 1000);
}

const PURGED_COLLECTIONS = [
  ['batches', 'updatedAt'],
  ['print_events', 'createdAt'],
  ['duplication_events', 'createdAt'],
  ['report_dispatches', 'updatedAt'],
  ['activity_feed', 'timestamp'],
];

async function deleteOlderThan(db, collection, field, cutoff) {
  let deleted = 0;
  for (;;) {
    const snap = await db.collection(collection).where(field, '<', cutoff).limit(PAGE).get();
    if (snap.empty) return deleted;
    const batch = db.batch();
    snap.docs.forEach((doc) => batch.delete(doc.ref));
    await batch.commit();
    deleted += snap.size;
  }
}

async function stripOldOperators(db, cutoff) {
  let stripped = 0;
  for (;;) {
    const snap = await db
      .collection('cards')
      .where('hasOperator', '==', true)
      .where('lastPrintedAt', '<', cutoff)
      .limit(PAGE)
      .get();
    if (snap.empty) return stripped;
    const batch = db.batch();
    snap.docs.forEach((doc) =>
      batch.update(doc.ref, {
        hasOperator: false,
        lastPrintedByUid: FieldValue.delete(),
        lastPrintedByName: FieldValue.delete(),
        lastBatchId: FieldValue.delete(),
      }),
    );
    await batch.commit();
    stripped += snap.size;
  }
}

/** Purge quotidienne. Retourne le nombre de documents traités par collection. */
async function purgeExpired(db, nowMs = Date.now()) {
  const cutoff = retentionCutoff(nowMs);
  const result = {};
  for (const [collection, field] of PURGED_COLLECTIONS) {
    result[collection] = await deleteOlderThan(db, collection, field, cutoff);
  }
  result.cardsStripped = await stripOldOperators(db, cutoff);
  return result;
}

module.exports = { RETENTION_DAYS, retentionCutoff, purgeExpired };
