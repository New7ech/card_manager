// Offre, quota, suspension et listes bornées.
const { describe, test, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const { orgs, scopeTo } = require('./layouts');
const {
  ST, key, newBatchId, batchDoc, newCards, confirmChunk, recordExport, offer, usageIdOf, inDays, JOURNAL_END,
} = require('./lot_client');

const SHA = 'a'.repeat(64);
const MONTH = usageIdOf(offer());
let env;
const root = (uid) => env.authenticatedContext(uid).firestore();
const db = (uid) => scopeTo('org-a', root(uid));
const admin = (fn) => env.withSecurityRulesDisabled((ctx) => fn(scopeTo('org-a', ctx.firestore())));
const setOrg = (data) => admin((org) => org.org.update(data));
const setUsed = (exported, id = MONTH) => admin((org) => org.doc(`usage/${id}`).set({ exported, updatedAt: ST() }));
const used = async (id = MONTH) => {
  let n;
  await admin(async (org) => { n = (await org.doc(`usage/${id}`).get()).data()?.exported ?? 0; });
  return n;
};
const create = async (...values) => {
  const id = newBatchId();
  await db('op').doc(`batches/${id}`).set(batchDoc('op', 'op', newCards(...values)));
  return id;
};
const move = (id, status, extra = {}) =>
  db('op').doc(`batches/${id}`).update({ status, updatedAt: ST(), ...extra });
const prepare = (id) => move(id, 'pdf_prepare', { pdfSha256: SHA });
const content = (...values) => {
  const d = batchDoc('op', 'op', newCards(...values));
  return Object.fromEntries(['items', 'itemKeys', 'reasons', 'cardCount', 'reprintCount', 'removedCount', 'mismatchCount']
    .map((k) => [k, d[k]]));
};
const resubmit = (id, ...values) => move(id, 'controle', content(...values));
const duplicate = () => db('imp').collection('duplication_events').add({
  operatorUid: 'imp', operatorName: 'imp', copies: 2, createdAt: ST(), fingerprint: 'AB'.repeat(16),
  reason: 'Commande client', expireAt: JOURNAL_END(),
});

before(async () => { env = await orgs.initialize(); });
after(async () => { await env.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled((ctx) => ctx.firestore().doc('platform_admins/plateforme').set({}));
  await admin(async (org) => {
    await org.org.set({ name: 'A', createdAt: ST(), updatedAt: ST(), ...offer() });
    for (const [uid, role] of [['chef', 'admin'], ['op', 'user'], ['imp', 'imprimerie']]) {
      await org.doc(`users/${uid}`).set({ uid, username: uid, role, status: 'active' });
    }
  });
});

describe('reglage de l\'offre', () => {
  const set = (uid, data, { skipLog, logPatch = {} } = {}) => {
    const store = root(uid);
    const batch = store.batch();
    const event = store.collection('orgs/org-a/offer_events').doc();
    batch.update(store.doc('orgs/org-a'), { ...data, offerEventId: event.id, updatedAt: ST() });
    if (!skipLog) batch.set(event, { ...data, byUid: uid, createdAt: ST(), ...logPatch });
    return batch.commit();
  };

  test('le super-admin seul, avec une trace fidele', async () => {
    await assertSucceeds(set('plateforme', offer({ quotaCards: 5000, suspended: true })));
    for (const uid of ['chef', 'op', 'libre']) await assertFails(set(uid, offer({ quotaCards: 9000 })));
    await assertFails(set('plateforme', offer({ quotaCards: 1 }), { skipLog: true }));
    await assertFails(set('plateforme', offer({ quotaCards: 1 }), { logPatch: { quotaCards: 2 } }));
    await assertSucceeds(db('chef').collection('offer_events').limit(20).get());
    await assertFails(db('op').collection('offer_events').limit(20).get());
  });

  test('valeurs invalides refusees', async () => {
    for (const bad of [{ plan: 'illimite' }, { quotaCards: 0 }, { quotaCards: 1.5 }, { quotaCards: null },
      { quotaMode: 'jour' }, { quotaId: 'mois-2026-12' }, { offerEndsAt: null }, { suspended: 'non' }]) {
      await assertFails(set('plateforme', offer(bad)), JSON.stringify(bad));
    }
  });
});

describe('compteur de cartes sorties', () => {
  test('reexporter le meme lot ne recompte rien ; seules les nouvelles cartes comptent', async () => {
    const id = await create('A-1', 'A-2');
    await prepare(id);
    await assertSucceeds(recordExport(db('op'), 'op', id));
    assert.equal(await used(), 2);
    await assertSucceeds(recordExport(db('op'), 'op', id, { channel: 'copie' }));
    assert.equal(await used(), 2);
    await move(id, 'enregistre_local');
    await move(id, 'brouillon');
    await assertSucceeds(resubmit(id, 'A-2', 'A-3'));
    await prepare(id);
    await assertSucceeds(recordExport(db('op'), 'op', id));
    assert.equal(await used(), 3);
  });

  test('compteur oublie, faux ou d\'une autre periode : sortie refusee', async () => {
    const id = await create('A-1', 'A-2');
    await prepare(id);
    for (const options of [
      { skipUsage: true }, { usagePatch: { exported: 1 } }, { usagePatch: { exported: 0 } },
      { usagePatch: { lastExportId: 'autre' } }, { usageId: 'mois-2020-1' }, { usageId: 'offre-202612010000' },
      // Doublons pour fausser le nombre de cartes.
      { usagePatch: { exported: 1 }, batchPatch: { exportedKeys: [key('A-1'), key('A-1')] } },
    ]) await assertFails(recordExport(db('op'), 'op', id, options), JSON.stringify(options));
    assert.equal(await used(), 0);
  });

  test('personne ne modifie le compteur directement', async () => {
    const id = await create('A-1');
    await prepare(id);
    await recordExport(db('op'), 'op', id);
    const b = (await db('op').doc(`batches/${id}`).get()).data();
    for (const uid of ['op', 'chef', 'plateforme']) {
      const ref = db(uid).doc(`usage/${MONTH}`);
      await assertFails(ref.delete());
      for (const exported of [0, 1, 2]) {
        await assertFails(ref.set({ exported, lastBatchId: id, lastExportId: b.lastExportId, updatedAt: ST() }));
      }
    }
  });

  test('pack : un seul compteur pour toute la duree', async () => {
    await setOrg(offer({ quotaMode: 'total', quotaCards: 2 }));
    const id = await create('A-1', 'A-2');
    await prepare(id);
    await assertFails(recordExport(db('op'), 'op', id, { usageId: MONTH }));
    await assertSucceeds(recordExport(db('op'), 'op', id));
    assert.equal(await used('offre-202612010000'), 2);
    await assertFails(create('A-3'));
    // Pack suivant : le quota augmente, le compteur continue.
    await setOrg({ quotaCards: 4 });
    await assertSucceeds(create('A-3'));
  });
});

describe('quota atteint', () => {
  test('nouveau lot refuse, lot commence toujours termine', async () => {
    const id = await create('A-1', 'A-2');
    await setUsed(2499);
    await assertSucceeds(create('A-9'));
    await setUsed(2500);
    await assertFails(create('A-8'));
    await prepare(id);
    await assertSucceeds(recordExport(db('op'), 'op', id));
    assert.equal(await used(), 2502);
    await move(id, 'enregistre_local');
    await move(id, 'brouillon');
    await assertFails(resubmit(id, 'A-1', 'A-2', 'A-3'));
    await assertSucceeds(resubmit(id, 'A-1', 'A-5')); // Numéro corrigé.
    await prepare(id);
    await assertSucceeds(recordExport(db('op'), 'op', id));
    await move(id, 'enregistre_local');
    await assertSucceeds(confirmChunk(db('op'), 'op', id));
    // Les cartes de visite ne consomment pas de quota.
    await assertSucceeds(duplicate());
  });
});

describe('service ferme', () => {
  for (const [name, patch] of [
    ['suspendu', { suspended: true }],
    ['offre echue', { offerEndsAt: inDays(-1) }],
  ]) {
    test(`${name} : rien de nouveau, mais tout se termine et se consulte`, async () => {
      const id = await create('A-1', 'A-2');
      const draft = await create('B-1', 'B-2');
      await move(draft, 'brouillon');
      await setOrg(patch);
      await assertFails(create('A-3'));
      await assertFails(duplicate());
      await assertFails(resubmit(draft, 'B-1', 'B-3')); // Vieux lot réutilisé.
      await assertSucceeds(resubmit(draft, 'B-1'));
      await prepare(id);
      await assertSucceeds(recordExport(db('op'), 'op', id));
      await move(id, 'envoye_imprimerie');
      await assertSucceeds(confirmChunk(db('op'), 'op', id));
      for (const name2 of ['batches', 'cards', 'print_events', 'members', 'reports']) {
        await assertSucceeds(db('chef').collection(name2).limit(500).get());
      }
      await assertSucceeds(db('chef').collection('activity_feed').add({
        userId: 'chef', username: 'chef', action: 'Export Donnees', details: '', count: null,
        timestamp: ST(), refId: 'org-a', expireAt: JOURNAL_END(),
      }));
    });
  }

  test('aucune offre enregistree : rien de nouveau', async () => {
    await admin((org) => org.org.set({ name: 'A', createdAt: ST(), updatedAt: ST() }));
    await assertFails(create('A-1'));
    await assertFails(duplicate());
  });
});

test('toute liste exige une limite de 500 au plus', async () => {
  for (const name of ['members', 'invitations', 'batches', 'cards', 'print_events', 'export_events',
    'student_images', 'duplication_events', 'reports', 'activity_feed', 'usage', 'offer_events']) {
    const c = db('chef').collection(name);
    await assertFails(c.get(), name);
    await assertFails(c.limit(501).get(), name);
    await assertSucceeds(c.limit(500).get(), name);
  }
  await assertFails(root('plateforme').collection('orgs').get());
  await assertSucceeds(root('plateforme').collection('orgs').limit(50).get());
});
