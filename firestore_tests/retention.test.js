// Conservation, effacement d'une personne et départ d'un membre.
const { describe, test, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app');
const { orgs, scopeTo } = require('./layouts');
const {
  ST, key, newBatchId, batchDoc, newCards, confirmChunk, recordExport, adminAction,
  offer, inDays, JOURNAL_END, CARD_END,
} = require('./lot_client');

const DELETE = () => firebase.firestore.FieldValue.delete();
const K = key('ETU-0001');
const HASH = crypto.createHash('sha256').update(K).digest('hex');

let env;
const root = (uid) => env.authenticatedContext(uid).firestore();
const db = (uid) => scopeTo('org-a', root(uid));
const read = async (docPath) => {
  let data;
  await env.withSecurityRulesDisabled(async (ctx) => {
    const snap = await scopeTo('org-a', ctx.firestore()).doc(docPath).get();
    data = snap.exists ? snap.data() : null;
  });
  return data;
};

before(async () => { env = await orgs.initialize(); });
after(async () => { await env.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    await ctx.firestore().doc('orgs/org-a').set({ name: 'A', createdAt: ST(), updatedAt: ST(), ...offer() });
    await ctx.firestore().doc('platform_admins/plateforme').set({});
    const org = scopeTo('org-a', ctx.firestore());
    for (const [uid, role] of [['chef', 'admin'], ['chef2', 'admin'], ['op', 'user'], ['imp', 'imprimerie']]) {
      await org.doc(`users/${uid}`).set({
        uid, username: uid, role, status: 'active', email: `${uid}@exemple.test`,
      });
    }
    await org.doc(`cards/${K}`).set({
      idType: 'matricule', printCount: 2, firstPrintedAt: ST(), lastPrintedAt: ST(),
      lastPrintedByUid: 'op', lastPrintedByName: 'op', lastBatchId: 'ancien', hasOperator: true,
      expireAt: CARD_END(),
    });
  });
});

describe('duree de conservation', () => {
  /** Réglage de l'organisation, avec sa trace. */
  const setDays = (uid, data, logPatch = {}) => {
    const store = root(uid);
    const log = scopeTo('org-a', store).collection('activity_feed').doc();
    const batch = store.batch();
    batch.update(store.doc('orgs/org-a'), { ...data, updatedAt: ST(), adminLogId: log.id });
    batch.set(log, {
      userId: uid, username: uid, action: 'Duree Conservation', details: 'Test', count: null,
      timestamp: ST(), refId: 'org-a', expireAt: JOURNAL_END(), ...logPatch,
    });
    return batch.commit();
  };

  test('un admin regle les durees proposees, avec sa trace', async () => {
    await assertSucceeds(setDays('chef', { journalDays: 180, cardDays: 730 }));
    await assertFails(setDays('op', { journalDays: 365, cardDays: 730 }));
    await assertFails(setDays('plateforme', { journalDays: 365, cardDays: 730 }));
    await assertFails(root('chef').doc('orgs/org-a').update({
      journalDays: 365, cardDays: 730, updatedAt: ST(),
    }));
  });

  test('duree trop courte, illimitee ou incoherente : refusee', async () => {
    for (const data of [
      { journalDays: 30, cardDays: 365 }, { journalDays: 120, cardDays: 30 },
      { journalDays: 120, cardDays: 36500 }, { journalDays: 730, cardDays: 365 },
      { journalDays: null, cardDays: null }, { journalDays: 120 },
    ]) await assertFails(setDays('chef', data), JSON.stringify(data));
  });

  test('chaque lot porte des dates conformes, impossibles a changer ensuite', async () => {
    const create = (patch) => {
      const id = newBatchId();
      return db('op').doc(`batches/${id}`).set({ ...batchDoc('op', 'op', newCards('ETU-1')), ...patch })
        .then(() => id);
    };
    for (const patch of [
      { expireAt: inDays(1) }, { expireAt: inDays(3650) }, { expireAt: null }, { expireAt: DELETE },
      { cardsExpireAt: inDays(1) }, { cardsExpireAt: inDays(3650) }, { cardsExpireAt: null },
    ]) {
      if (patch.expireAt === DELETE) {
        const { expireAt, ...without } = batchDoc('op', 'op', newCards('ETU-1'));
        await assertFails(db('op').doc(`batches/${newBatchId()}`).set(without));
      } else await assertFails(create(patch));
    }
    const id = await assertSucceeds(create({}));
    for (const uid of ['op', 'chef']) {
      await assertFails(db(uid).doc(`batches/${id}`).update({ expireAt: inDays(1), updatedAt: ST() }));
      await assertFails(db(uid).doc(`batches/${id}`).update({
        status: 'brouillon', expireAt: inDays(1), updatedAt: ST(),
      }));
    }
  });

  test('la duree reglee s\'applique aux nouveaux lots, cartes et journaux', async () => {
    await setDays('chef', { journalDays: 180, cardDays: 730 });
    const id = newBatchId();
    const doc = batchDoc('op', 'op', newCards('ETU-2'));
    await assertFails(db('op').doc(`batches/${id}`).set(doc));
    await assertSucceeds(db('op').doc(`batches/${id}`).set({
      ...doc, expireAt: inDays(180), cardsExpireAt: inDays(730),
    }));
    await db('op').doc(`batches/${id}`).update({
      status: 'pdf_prepare', pdfSha256: 'a'.repeat(64), updatedAt: ST(),
    });
    await assertFails(recordExport(db('op'), 'op', id, { eventPatch: { expireAt: inDays(1) } }));
    await assertSucceeds(recordExport(db('op'), 'op', id));
    await db('op').doc(`batches/${id}`).update({ status: 'envoye_imprimerie', updatedAt: ST() });
    assert.equal(await confirmChunk(db('op'), 'op', id), true);
    const lot = await read(`batches/${id}`);
    const card = await read(`cards/${key('ETU-2')}`);
    const event = await read(`print_events/${id}_${key('ETU-2')}`);
    const report = await read(`reports/${id}_audit`);
    assert.ok(card.expireAt.isEqual(lot.cardsExpireAt));
    assert.ok(event.expireAt.isEqual(lot.expireAt));
    assert.ok(report.expireAt.isEqual(lot.expireAt));
  });

  test('journal : date de fin obligatoire et conforme', async () => {
    const entry = (extra) => db('chef').collection('activity_feed').add({
      userId: 'chef', username: 'chef', action: 'Export Donnees', details: 'Test', count: null,
      timestamp: ST(), refId: 'org-a', ...extra,
    });
    await assertSucceeds(entry({ expireAt: JOURNAL_END() }));
    await assertFails(entry({}));
    await assertFails(entry({ expireAt: inDays(1) }));
  });

  test('purge automatique declaree pour chaque collection qui expire', () => {
    const config = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'firestore.indexes.json'), 'utf8'));
    const ttl = config.fieldOverrides
      .filter((f) => f.ttl === true && f.fieldPath === 'expireAt').map((f) => f.collectionGroup).sort();
    assert.deepEqual(ttl, ['activity_feed', 'batches', 'cards', 'crash_reports', 'duplication_events', 'export_events',
      'members', 'print_events', 'reports', 'student_images']);
  });
});

describe('effacement d\'une personne', () => {
  /** Comme l'application : trace puis suppression, en une opération. */
  const erase = (uid, { logPatch = {}, logId = `effacement_ancien_${HASH}`, skipLog } = {}) => {
    const org = db(uid);
    const batch = org.batch();
    if (!skipLog) {
      batch.set(org.doc(`activity_feed/${logId}`), {
        userId: uid, username: uid, action: 'Effacement Carte', details: 'Demande de la personne',
        count: null, timestamp: ST(), refId: HASH, expireAt: JOURNAL_END(), ...logPatch,
      });
    }
    batch.delete(org.doc(`cards/${K}`));
    return batch.commit();
  };

  test('un admin efface avec motif ; la trace ne contient pas le numero', async () => {
    await assertSucceeds(erase('chef'));
    assert.equal(await read(`cards/${K}`), null);
    const log = await read(`activity_feed/effacement_ancien_${HASH}`);
    assert.ok(!JSON.stringify(log).includes('ETU-0001'));
  });

  test('numero avec « / » : meme empreinte dans l\'app et dans les regles', async () => {
    const other = key('ETU/2026/1');
    const hash = crypto.createHash('sha256').update(other).digest('hex');
    await env.withSecurityRulesDisabled((ctx) =>
      scopeTo('org-a', ctx.firestore()).doc(`cards/${other}`).set({ printCount: 1 }));
    const org = db('chef');
    const batch = org.batch();
    batch.set(org.doc(`activity_feed/effacement_inconnu_${hash}`), {
      userId: 'chef', username: 'chef', action: 'Effacement Carte', details: 'Demande ecrite',
      count: null, timestamp: ST(), refId: hash, expireAt: JOURNAL_END(),
    });
    batch.delete(org.doc(`cards/${other}`));
    await assertSucceeds(batch.commit());
  });

  test('sans trace, sans motif ou avec la trace d\'une autre carte : refuse', async () => {
    await assertFails(erase('chef', { skipLog: true }));
    await assertFails(erase('chef', { logPatch: { details: ' ' } }));
    await assertFails(erase('chef', { logPatch: { refId: 'f'.repeat(64) } }));
    await assertFails(erase('chef', { logPatch: { action: 'Blocage' } }));
    await assertFails(erase('chef', { logId: 'autre' }));
  });

  test('operateur, imprimerie, super-admin : refuse', async () => {
    for (const uid of ['op', 'imp', 'plateforme']) await assertFails(erase(uid));
  });

  test('un admin n\'efface pas l\'historique de ses propres impressions', async () => {
    await env.withSecurityRulesDisabled((ctx) =>
      scopeTo('org-a', ctx.firestore()).doc(`cards/${K}`).update({ lastPrintedByUid: 'chef' }));
    await assertFails(erase('chef'));
    await assertSucceeds(erase('chef2'));
  });
});

describe('depart et suppression d\'un membre', () => {
  const gone = () => ({ status: 'deleted', email: DELETE(), expireAt: JOURNAL_END() });
  const act = (uid, target, action, data) =>
    adminAction(db(uid), uid, uid, `users/${target}`, action, target, data);

  test('un membre supprime son compte ; email efface, fiche a duree limitee', async () => {
    await assertSucceeds(act('op', 'op', 'Depart', gone()));
    const member = await read('users/op');
    assert.equal(member.email, undefined);
    assert.equal(member.status, 'deleted');
    // Plus aucun droit ensuite, pas meme de remettre son email.
    await assertFails(db('op').collection('batches').where('ownerUid', '==', 'op').limit(500).get());
    await assertFails(db('op').doc('users/op').update({ email: 'op@exemple.test', updatedAt: ST() }));
  });

  test('email conserve, fiche sans fin, sans trace ou pour un autre : refuse', async () => {
    await assertFails(act('op', 'op', 'Depart', { status: 'deleted', expireAt: JOURNAL_END() }));
    await assertFails(act('op', 'op', 'Depart', { status: 'deleted', email: DELETE() }));
    await assertFails(act('op', 'op', 'Depart', { ...gone(), role: 'admin' }));
    await assertFails(act('op', 'op', 'Depart', { ...gone(), status: 'blocked' }));
    await assertFails(db('op').doc('users/op').update({ ...gone(), updatedAt: ST() }));
    await assertFails(act('op', 'imp', 'Depart', gone()));
  });

  test('un admin ne part pas sans qu\'un autre admin change son role', async () => {
    await assertFails(act('chef', 'chef', 'Depart', gone()));
    await assertSucceeds(act('chef2', 'chef', 'Modif Role', { role: 'user' }));
    await assertSucceeds(act('chef', 'chef', 'Depart', gone()));
  });

  test('suppression par un admin : memes effacements ; deblocage : la fiche n\'expire plus', async () => {
    await assertFails(act('chef', 'op', 'Suppression', { status: 'deleted' }));
    await assertFails(act('chef', 'op', 'Blocage', { status: 'blocked', expireAt: JOURNAL_END() }));
    await assertFails(act('chef', 'op', 'Blocage', { status: 'blocked', email: DELETE() }));
    await assertSucceeds(act('chef', 'op', 'Suppression', gone()));
    await assertFails(act('chef', 'op', 'Deblocage', { status: 'active' }));
    await assertSucceeds(act('chef', 'op', 'Deblocage', { status: 'active', expireAt: DELETE() }));
  });
});

test('export : seul un admin liste les empreintes de cartes', async () => {
  await assertSucceeds(db('chef').collection('student_images').limit(500).get());
  for (const uid of ['op', 'imp', 'plateforme']) await assertFails(db(uid).collection('student_images').limit(500).get());
});
