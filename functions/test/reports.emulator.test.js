// Envoi idempotent des rapports, traçage des échecs et purge de rétention,
// sur l'émulateur Firestore (Telegram simulé, données fictives).
const { test, before, beforeEach } = require('node:test');
const assert = require('node:assert/strict');

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  test('emulateur Firestore requis', { skip: 'FIRESTORE_EMULATOR_HOST absent' }, () => {});
  return;
}

const { initializeApp, getApps } = require('firebase-admin/app');
const { getFirestore, Timestamp } = require('firebase-admin/firestore');
const ops = require('../batch_ops');
const reports = require('../reports');
const { purgeExpired } = require('../retention');

const PROJECT = 'demo-card-manager';
let db;

async function clearFirestore() {
  const host = process.env.FIRESTORE_EMULATOR_HOST;
  await fetch(
    `http://${host}/emulator/v1/projects/${PROJECT}/databases/(default)/documents`,
    { method: 'DELETE' },
  );
}

/** Telegram simulé : enregistre les envois, échoue pour les chatId listés. */
function fakeTelegram(failing = new Set()) {
  const sent = [];
  const send = async (token, chatId, text) => {
    assert.equal(token, 'token-fictif');
    if (failing.has(chatId)) throw new Error('HTTP 403');
    sent.push({ chatId, text });
  };
  return { sent, send };
}

async function confirmedBatch() {
  const items = [
    { idType: 'matricule', value: 'ETU-0001', decision: 'new', reason: '' },
  ];
  const { batchId } = await ops.submitBatch(db, 'u1', { items });
  await ops.transitionBatch(db, 'u1', { batchId, to: 'pdf_prepare', pdfSha256: 'c'.repeat(64) });
  await ops.transitionBatch(db, 'u1', { batchId, to: 'envoye_imprimerie' });
  await ops.confirmBatch(db, 'u1', { batchId });
  return batchId;
}

async function addRecipient(id, chatId, kinds = ['audit', 'final']) {
  await db.doc(`report_recipients/${id}`).set({ label: id, chatId, kinds, active: true });
}

before(() => {
  if (getApps().length === 0) initializeApp({ projectId: PROJECT });
  db = getFirestore();
});

beforeEach(async () => {
  await clearFirestore();
  await db.doc('users/u1').set({ uid: 'u1', role: 'user', status: 'active', username: 'amina_diallo' });
  await db.doc('users/u2').set({ uid: 'u2', role: 'user', status: 'active', username: 'jean_martin' });
  await db.doc('users/adm').set({ uid: 'adm', role: 'admin', status: 'active', username: 'admin_un' });
});

test('audit envoye une seule fois, meme si le declencheur est rejoue', async () => {
  await addRecipient('admins', '-1001');
  const batchId = await confirmedBatch();
  const telegram = fakeTelegram();

  const first = await reports.dispatchBatchReport({ db, batchId, kind: 'audit', token: 'token-fictif', send: telegram.send });
  const second = await reports.dispatchBatchReport({ db, batchId, kind: 'audit', token: 'token-fictif', send: telegram.send });

  assert.equal(first.status, 'sent');
  assert.equal(second.status, 'already_sent');
  assert.equal(telegram.sent.length, 1);
  assert.match(telegram.sent[0].text, /\[Audit\]/);
  const dispatch = (await db.doc(`report_dispatches/${batchId}_audit`).get()).data();
  assert.equal(dispatch.status, 'sent');
});

test('aucun destinataire : echec trace et visible des admins', async () => {
  const batchId = await confirmedBatch();
  const result = await reports.dispatchBatchReport({ db, batchId, kind: 'audit', token: 'token-fictif', send: fakeTelegram().send });
  assert.equal(result.status, 'failed');
  const dispatch = (await db.doc(`report_dispatches/${batchId}_audit`).get()).data();
  assert.equal(dispatch.status, 'failed');
  assert.match(dispatch.lastError, /Aucun destinataire/);
  const feed = await db.collection('activity_feed').where('action', '==', 'Echec Rapport').get();
  assert.equal(feed.size, 1);
});

test('token absent : echec trace, rien envoye', async () => {
  await addRecipient('admins', '-1001');
  const batchId = await confirmedBatch();
  const telegram = fakeTelegram();
  const result = await reports.dispatchBatchReport({ db, batchId, kind: 'audit', token: '', send: telegram.send });
  assert.equal(result.status, 'failed');
  assert.equal(telegram.sent.length, 0);
});

test('nouvelle tentative : seuls les destinataires en echec sont relances', async () => {
  await addRecipient('a', '-1001');
  await addRecipient('b', '-1002');
  const batchId = await confirmedBatch();

  const flaky = fakeTelegram(new Set(['-1002']));
  const first = await reports.dispatchBatchReport({ db, batchId, kind: 'audit', token: 'token-fictif', send: flaky.send });
  assert.equal(first.status, 'failed');
  assert.deepEqual(flaky.sent.map((s) => s.chatId), ['-1001']);

  const healthy = fakeTelegram();
  const retry = await reports.requestReport(db, 'adm', { batchId, kind: 'audit' }, { token: 'token-fictif', send: healthy.send });
  assert.equal(retry.status, 'sent');
  assert.deepEqual(healthy.sent.map((s) => s.chatId), ['-1002']);
});

test('envoi simultane : un seul envoi grace au bail', async () => {
  await addRecipient('admins', '-1001');
  const batchId = await confirmedBatch();
  const telegram = fakeTelegram();
  const slowSend = async (...args) => {
    await new Promise((r) => setTimeout(r, 200));
    return telegram.send(...args);
  };
  const results = await Promise.all([
    reports.dispatchBatchReport({ db, batchId, kind: 'final', token: 'token-fictif', send: slowSend }),
    reports.dispatchBatchReport({ db, batchId, kind: 'final', token: 'token-fictif', send: slowSend }),
  ]);
  assert.equal(telegram.sent.length, 1, JSON.stringify(results));
});

test('rapport final : proprietaire ou admin, lot termine uniquement', async () => {
  await addRecipient('direction', '-2001', ['final']);
  const batchId = await confirmedBatch();
  const telegram = fakeTelegram();
  const opts = { token: 'token-fictif', send: telegram.send };

  await assert.rejects(
    reports.requestReport(db, 'u2', { batchId, kind: 'final' }, opts),
    (e) => e.code === 'permission-denied',
  );
  await assert.rejects(
    reports.requestReport(db, 'u1', { batchId, kind: 'audit' }, opts),
    (e) => e.code === 'permission-denied',
  );
  const ok = await reports.requestReport(db, 'u1', { batchId, kind: 'final' }, opts);
  assert.equal(ok.status, 'sent');
  const again = await reports.requestReport(db, 'u1', { batchId, kind: 'final' }, opts);
  assert.equal(again.status, 'already_sent');
  assert.equal(telegram.sent.length, 1);
  assert.match(telegram.sent[0].text, /\[Rapport final\]/);

  const { batchId: pending } = await ops.submitBatch(db, 'u1', {
    items: [{ idType: 'matricule', value: 'ETU-0999', decision: 'new', reason: '' }],
  });
  await assert.rejects(
    reports.requestReport(db, 'u1', { batchId: pending, kind: 'final' }, opts),
    (e) => e.code === 'failed-precondition',
  );
});

test('retention : detail purge apres 4 mois, trace minimale de la carte conservee', async () => {
  const batchId = await confirmedBatch();
  const now = Date.now();
  const old = Timestamp.fromMillis(now - 130 * 24 * 3600 * 1000);

  // Vieillit artificiellement le lot et ses traces.
  await db.doc(`batches/${batchId}`).update({ updatedAt: old });
  await db.doc(`print_events/${batchId}_matricule_ETU-0001`).update({ createdAt: old });
  await db.doc('cards/matricule_ETU-0001').update({ lastPrintedAt: old });
  const feed = await db.collection('activity_feed').get();
  await Promise.all(feed.docs.map((d) => d.ref.update({ timestamp: old })));
  // Une trace récente ne doit pas être touchée.
  await db.doc('print_events/recent').set({ cardKey: 'x', createdAt: Timestamp.now() });

  const result = await purgeExpired(db, now);
  assert.equal(result.batches, 1);
  assert.equal(result.print_events, 1);
  assert.equal(result.cardsStripped, 1);

  const card = (await db.doc('cards/matricule_ETU-0001').get()).data();
  assert.equal(card.printCount, 1);
  assert.ok(card.lastPrintedAt);
  assert.equal(card.lastPrintedByName, undefined);
  assert.equal(card.lastPrintedByUid, undefined);
  assert.equal(card.lastBatchId, undefined);
  assert.ok((await db.doc('print_events/recent').get()).exists);
  assert.equal((await db.collection('activity_feed').get()).size, 0);
});

test('audit des roles (lecture seule) : comptes sans acces et admins actifs', async () => {
  const { auditRoles } = require('../scripts/audit-roles');
  await db.doc('users/sansRole').set({ username: 'sara_benali', status: 'active' });
  await db.doc('users/inconnu').set({ username: 'x', role: 'superadmin', status: 'active' });
  const before = (await db.collection('users').get()).docs.map((d) => [d.id, d.data()]);

  const report = await auditRoles(db);
  assert.equal(report.total, 5);
  assert.equal(report.adminsActifs, 1);
  assert.deepEqual(report.sansAcces.map((u) => u.uid).sort(), ['inconnu', 'sansRole']);
  assert.equal(report.parRole.absent, 1);

  // Aucune écriture.
  const after = (await db.collection('users').get()).docs.map((d) => [d.id, d.data()]);
  assert.deepEqual(after, before);
});
