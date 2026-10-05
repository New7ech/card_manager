// Tests d'intégration des transactions sur l'émulateur Firestore.
// Lancement depuis la racine du dépôt :
//   firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix functions run test:emulator"
const { test, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  test('emulateur Firestore requis', { skip: 'FIRESTORE_EMULATOR_HOST absent' }, () => {});
  return;
}

const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const ops = require('../batch_ops');

const PROJECT = 'demo-card-manager';
let db;

const item = (value, decision = 'new', reason = '') => ({
  idType: 'matricule',
  value,
  decision,
  reason,
});

async function clearFirestore() {
  const host = process.env.FIRESTORE_EMULATOR_HOST;
  await fetch(
    `http://${host}/emulator/v1/projects/${PROJECT}/databases/(default)/documents`,
    { method: 'DELETE' },
  );
}

async function batchReadyToConfirm(uid, items) {
  const { batchId } = await ops.submitBatch(db, uid, { items });
  await ops.transitionBatch(db, uid, { batchId, to: 'pdf_prepare', pdfSha256: 'a'.repeat(64) });
  await ops.transitionBatch(db, uid, { batchId, to: 'enregistre_local' });
  return batchId;
}

before(() => {
  initializeApp({ projectId: PROJECT });
  db = getFirestore();
});

beforeEach(async () => {
  await clearFirestore();
  const users = {
    u1: { role: 'user', status: 'active', username: 'amina_diallo' },
    u2: { role: 'user', status: 'active', username: 'jean_martin' },
    imp: { role: 'imprimerie', status: 'active', username: 'fatou_ndiaye' },
    adm: { role: 'admin', status: 'active', username: 'admin_un' },
  };
  for (const [uid, profile] of Object.entries(users)) {
    await db.doc(`users/${uid}`).set({ uid, ...profile });
  }
});

test('cycle complet : la carte n\'est marquee imprimee qu\'a la confirmation', async () => {
  const batchId = await batchReadyToConfirm('u1', [item('ETU-0001')]);
  // PDF préparé et enregistré : toujours pas imprimée.
  assert.equal((await db.doc('cards/matricule_ETU-0001').get()).exists, false);

  const result = await ops.confirmBatch(db, 'u1', { batchId });
  assert.equal(result.ok, true);

  const card = (await db.doc('cards/matricule_ETU-0001').get()).data();
  assert.equal(card.printCount, 1);
  assert.equal(card.lastPrintedByName, 'amina_diallo');
  const event = (await db.doc(`print_events/${batchId}_matricule_ETU-0001`).get()).data();
  assert.equal(event.kind, 'print');
  assert.equal((await db.doc(`batches/${batchId}`).get()).data().status, 'impression_confirmee');
  assert.equal((await db.doc('users/u1').get()).data().stats.impressionsConfirmees, 1);
});

test('deux operateurs ne confirment pas la meme carte inedite en parallele', async () => {
  const lot1 = await batchReadyToConfirm('u1', [item('ETU-0042')]);
  const lot2 = await batchReadyToConfirm('u2', [item('ETU-0042')]);

  const results = await Promise.all([
    ops.confirmBatch(db, 'u1', { batchId: lot1 }),
    ops.confirmBatch(db, 'u2', { batchId: lot2 }),
  ]);

  assert.equal(results.filter((r) => r.ok).length, 1, JSON.stringify(results));
  const loser = results.find((r) => !r.ok);
  assert.deepEqual(loser.conflicts, ['ETU-0042']);
  assert.equal(loser.status, 'brouillon');
  assert.equal((await db.doc('cards/matricule_ETU-0042').get()).data().printCount, 1);
  const events = await db.collection('print_events').where('cardKey', '==', 'matricule_ETU-0042').get();
  assert.equal(events.size, 1);
});

test('carte deja imprimee : soumission refusee sans decision, acceptee avec motif', async () => {
  const lot1 = await batchReadyToConfirm('u1', [item('ETU-0007')]);
  await ops.confirmBatch(db, 'u1', { batchId: lot1 });

  await assert.rejects(
    ops.submitBatch(db, 'u2', { items: [item('ETU-0007')] }),
    (e) => e.code === 'failed-precondition',
  );

  const lot2 = await batchReadyToConfirm('u2', [item('ETU-0007', 'reprint', 'Carte perdue')]);
  const result = await ops.confirmBatch(db, 'u2', { batchId: lot2 });
  assert.equal(result.reprints, 1);
  const event = (await db.doc(`print_events/${lot2}_matricule_ETU-0007`).get()).data();
  assert.equal(event.kind, 'reprint');
  assert.equal(event.reason, 'Carte perdue');
  assert.equal(event.printIndex, 2);
});

test('transition invalide refusee (contrôle -> confirmation directe)', async () => {
  const { batchId } = await ops.submitBatch(db, 'u1', { items: [item('ETU-0100')] });
  await assert.rejects(
    ops.confirmBatch(db, 'u1', { batchId }),
    (e) => e.code === 'failed-precondition',
  );
  assert.equal((await db.doc('cards/matricule_ETU-0100').get()).exists, false);
});

test('lot annule : plus aucune transition possible', async () => {
  const { batchId } = await ops.submitBatch(db, 'u1', { items: [item('ETU-0200')] });
  await ops.transitionBatch(db, 'u1', { batchId, to: 'annule', reason: 'Erreur de saisie' });
  await assert.rejects(
    ops.transitionBatch(db, 'u1', { batchId, to: 'pdf_prepare', pdfSha256: 'b'.repeat(64) }),
    (e) => e.code === 'failed-precondition',
  );
});

test('droits : imprimerie ne soumet pas de lot, un autre user ne touche pas au lot', async () => {
  await assert.rejects(
    ops.submitBatch(db, 'imp', { items: [item('ETU-0300')] }),
    (e) => e.code === 'permission-denied',
  );
  const batchId = await batchReadyToConfirm('u1', [item('ETU-0300')]);
  await assert.rejects(
    ops.confirmBatch(db, 'u2', { batchId }),
    (e) => e.code === 'permission-denied',
  );
  // L'admin peut confirmer le lot d'un opérateur.
  assert.equal((await ops.confirmBatch(db, 'adm', { batchId })).ok, true);
});

test('duplication : imprimerie tracee, user refuse', async () => {
  const { eventId } = await ops.recordDuplication(db, 'imp', { copies: 12 });
  const event = (await db.doc(`duplication_events/${eventId}`).get()).data();
  assert.equal(event.copies, 12);
  assert.equal((await db.doc('users/imp').get()).data().stats.duplication, 12);

  await assert.rejects(
    ops.recordDuplication(db, 'u1', { copies: 2 }),
    (e) => e.code === 'permission-denied',
  );
  await assert.rejects(
    ops.recordDuplication(db, 'imp', { copies: 31 }),
    (e) => e.code === 'invalid-argument',
  );
});

test('identifiant de lot fourni par le client : une seule creation malgre les tentatives', async () => {
  const batchId = 'AbCdEfGhIjKlMnOpQrSt';
  const items = [item('ETU-0500')];
  await ops.submitBatch(db, 'u1', { batchId, items });
  // Réponse perdue : la nouvelle tentative retrouve le lot déjà contrôlé.
  await assert.rejects(
    ops.submitBatch(db, 'u1', { batchId, items }),
    (e) => e.code === 'failed-precondition',
  );
  const lots = await db.collection('batches').where('ownerUid', '==', 'u1').get();
  assert.equal(lots.size, 1);
  assert.equal(lots.docs[0].id, batchId);

  // Le lot d'un autre opérateur ne peut pas être repris avec son identifiant.
  await assert.rejects(
    ops.submitBatch(db, 'u2', { batchId, items }),
    (e) => e.code === 'permission-denied',
  );
  await assert.rejects(
    ops.submitBatch(db, 'u1', { batchId: '../users/u1', items }),
    (e) => e.code === 'invalid-argument',
  );
});
