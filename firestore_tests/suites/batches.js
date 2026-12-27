// Cycle de vie des lots sans serveur (formule Spark) : les écritures sont
// faites comme par l'application (transactions client) et validées par les
// règles. Comptes et matricules fictifs.
const { describe, test, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app');
require('firebase/compat/firestore');

const { FieldValue, Timestamp } = firebase.firestore;
const lot = require('../lot_client');

const { ST, key, newBatchId, newCards } = lot;

module.exports = (layout) => {

const PROFILES = {
  admin1: { role: 'admin', status: 'active', username: 'admin_un' },
  user1: { role: 'user', status: 'active', username: 'amina_diallo' },
  user2: { role: 'user', status: 'active', username: 'jean_martin' },
  imp1: { role: 'imprimerie', status: 'active', username: 'fatou_ndiaye' },
};

let env;
const db = (uid) => layout.scope(env.authenticatedContext(uid).firestore());
const batchDoc = (uid, items) => lot.batchDoc(uid, PROFILES[uid].username, items);
const confirmChunk = (actorUid, batchId, options) =>
  lot.confirmChunk(db(actorUid), actorUid, batchId, options);

async function move(uid, batchId, to, extra = {}) {
  return db(uid).doc(`batches/${batchId}`).update({ status: to, updatedAt: ST(), ...extra });
}

/**
 * Validation comme FirestoreBatchBackend.submit : transaction qui LIT
 * d'abord le lot (inexistant) puis le crée.
 */
async function submitLot(uid, batchId, items) {
  const client = db(uid);
  return client.runTransaction(async (tx) => {
    const ref = client.doc(`batches/${batchId}`);
    const snap = await tx.get(ref);
    if (snap.exists) throw new Error('lot deja existant');
    tx.set(ref, batchDoc(uid, items));
  });
}

/** Rapport final comme FirestoreBatchBackend.publishFinalReport. */
async function publishFinal(uid, batchId) {
  const client = db(uid);
  return client.runTransaction(async (tx) => {
    const reportRef = client.doc(`reports/${batchId}_final`);
    if ((await tx.get(reportRef)).exists) return false;
    const b = (await tx.get(client.doc(`batches/${batchId}`))).data();
    tx.set(reportRef, {
      batchId,
      kind: 'final',
      ownerUid: b.ownerUid,
      ownerName: b.ownerName,
      createdByUid: uid,
      createdAt: ST(),
      seenBy: [],
      expireAt: b.expireAt,
    });
    return true;
  });
}

/** Lot validé puis « envoyé à l'imprimerie », prêt à être confirmé. */
async function readyLot(uid, items) {
  const batchId = newBatchId();
  await assertSucceeds(submitLot(uid, batchId, items));
  await assertSucceeds(move(uid, batchId, 'pdf_prepare', { pdfSha256: 'a'.repeat(64) }));
  await assertSucceeds(lot.recordExport(db(uid), uid, batchId));
  await assertSucceeds(move(uid, batchId, 'envoye_imprimerie'));
  return batchId;
}

async function confirmAll(actorUid, batchId) {
  while (!(await confirmChunk(actorUid, batchId))) {
    // Paquet suivant.
  }
}

async function adminRead(docPath) {
  let data;
  await env.withSecurityRulesDisabled(async (ctx) => {
    const snap = await layout.scope(ctx.firestore()).doc(docPath).get();
    data = snap.exists ? snap.data() : null;
  });
  return data;
}

before(async () => {
  env = await layout.initialize();
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    await ctx.firestore().doc('orgs/org-a').set({ name: 'A', ...lot.offer() });
    const store = layout.scope(ctx.firestore());
    for (const [uid, profile] of Object.entries(PROFILES)) {
      await store.doc(`users/${uid}`).set({ uid, ...profile });
    }
    // Carte déjà imprimée une fois.
    await store.doc(`cards/${key('ETU-0001')}`).set({
      idType: 'matricule',
      printCount: 1,
      firstPrintedAt: Timestamp.now(),
      lastPrintedAt: Timestamp.now(),
      lastPrintedByUid: 'user2',
      lastPrintedByName: 'jean_martin',
      lastBatchId: 'ancien',
      hasOperator: true,
    });
  });
});

describe('lot : validation (brouillon -> controle)', () => {
  test("validation par un user, comme l'app (transaction avec lecture prealable)", async () => {
    await assertSucceeds(submitLot('user1', newBatchId(), newCards('ETU-0110')));
    await assertSucceeds(submitLot('admin1', newBatchId(), newCards('ETU-0111')));
  });

  test("lecture d'un lot inexistant : permise, mais pas celle du lot d'un autre", async () => {
    await assertSucceeds(db('user1').doc(`batches/${newBatchId()}`).get());
    const id = newBatchId();
    await submitLot('user2', id, newCards('ETU-0112'));
    await assertFails(db('user1').doc(`batches/${id}`).get());
    await assertFails(db('imp1').doc(`batches/${newBatchId()}`).get());
  });

  test('lot valide accepte', async () => {
    await assertSucceeds(
      db('user1').doc(`batches/${newBatchId()}`).set(batchDoc('user1', newCards('ETU-0100', 'ETU-0101'))),
    );
  });

  test('lot mal forme ou au nom d\'un autre : refuse', async () => {
    const base = () => batchDoc('user1', newCards('ETU-0100'));
    for (const broken of [
      { ...base(), ownerUid: 'user2' },
      { ...base(), ownerName: 'jean_martin' },
      { ...base(), status: 'impression_confirmee' },
      { ...base(), cardCount: 5 },
      { ...base(), reasons: { [key('ETU-9999')]: 'motif' }, reprintCount: 1 },
      { ...base(), confirmedKeys: [key('ETU-0100')], confirmedCount: 1 },
      { ...base(), itemKeys: [key('ETU-0100'), key('ETU-0100')], cardCount: 2 },
      { ...base(), createdAt: Timestamp.fromDate(new Date('2020-01-01')) },
    ]) {
      await assertFails(db('user1').doc(`batches/${newBatchId()}`).set(broken));
    }
    await assertFails(db('user1').doc('batches/court').set(base()));
  });

  test('imprimerie : aucun lot etudiant', async () => {
    await assertFails(
      db('imp1').doc(`batches/${newBatchId()}`).set(batchDoc('imp1', newCards('ETU-0100'))),
    );
  });
});

describe('lot : transitions', () => {
  test('transitions valides du proprietaire', async () => {
    const id = newBatchId();
    await db('user1').doc(`batches/${id}`).set(batchDoc('user1', newCards('ETU-0200')));
    await assertSucceeds(move('user1', id, 'brouillon'));
    await assertSucceeds(move('user1', id, 'controle'));
    await assertSucceeds(move('user1', id, 'pdf_prepare', { pdfSha256: 'b'.repeat(64) }));
    await assertFails(move('user1', id, 'enregistre_local')); // sortie non tracée
    await assertSucceeds(lot.recordExport(db('user1'), 'user1', id));
    await assertSucceeds(move('user1', id, 'enregistre_local'));
    await assertSucceeds(move('user1', id, 'annule', { cancelReason: 'Erreur de saisie' }));
  });

  test('transitions invalides refusees', async () => {
    const id = newBatchId();
    await db('user1').doc(`batches/${id}`).set(batchDoc('user1', newCards('ETU-0201')));
    await assertFails(move('user1', id, 'envoye_imprimerie'));
    await assertFails(move('user1', id, 'impression_confirmee'));
    await assertFails(move('user1', id, 'pdf_prepare')); // sans empreinte
    await assertFails(move('user1', id, 'pdf_prepare', { pdfSha256: 'pas-un-hash' }));
    await assertSucceeds(move('user1', id, 'annule'));
    await assertFails(move('user1', id, 'brouillon')); // lot annulé : terminal
  });

  test('admin : annule le lot d\'un autre, mais ne le fait pas avancer', async () => {
    const id = newBatchId();
    await db('user1').doc(`batches/${id}`).set(batchDoc('user1', newCards('ETU-0202')));
    await assertFails(move('admin1', id, 'pdf_prepare', { pdfSha256: 'c'.repeat(64) }));
    await assertFails(move('user2', id, 'annule'));
    await assertSucceeds(move('admin1', id, 'annule'));
  });

  test('lot confirme : plus aucune transition', async () => {
    const id = await readyLot('user1', newCards('ETU-0203'));
    await confirmAll('user1', id);
    for (const to of ['annule', 'brouillon', 'envoye_imprimerie']) {
      await assertFails(move('user1', id, to));
      await assertFails(move('admin1', id, to));
    }
  });
});

describe('confirmation', () => {
  test('carte inedite : marquee imprimee seulement a la confirmation', async () => {
    const id = await readyLot('user1', newCards('ETU-0300', 'ETU-0301'));
    assert.equal(await adminRead(`cards/${key('ETU-0300')}`), null);

    await assertSucceeds(confirmAll('user1', id));
    const card = await adminRead(`cards/${key('ETU-0300')}`);
    assert.equal(card.printCount, 1);
    assert.equal(card.lastPrintedByName, 'amina_diallo');
    const event = await adminRead(`print_events/${id}_${key('ETU-0300')}`);
    assert.equal(event.kind, 'print');
    assert.equal((await adminRead(`batches/${id}`)).status, 'impression_confirmee');
    assert.ok(await adminRead(`reports/${id}_audit`), "rapport d'audit cree");
  });

  test('lot de 13 cartes : confirme en 3 paquets', async () => {
    const values = Array.from({ length: 13 }, (_, i) => `ETU-1${String(i).padStart(3, '0')}`);
    const id = await readyLot('user1', newCards(...values));
    assert.equal(await confirmChunk('user1', id), false);
    assert.equal((await adminRead(`batches/${id}`)).status, 'confirmation_en_cours');
    // Un lot partiellement confirmé ne peut plus être annulé.
    await assertFails(move('user1', id, 'annule'));
    assert.equal(await confirmChunk('user1', id), false);
    assert.equal(await confirmChunk('user1', id), true);
    assert.equal((await adminRead(`batches/${id}`)).confirmedCount, 13);
  });

  test('paquet de plus de 6 cartes refuse (limite des regles)', async () => {
    const values = Array.from({ length: 7 }, (_, i) => `ETU-2${String(i).padStart(3, '0')}`);
    const id = await readyLot('user1', newCards(...values));
    await assertFails(confirmChunk('user1', id, { size: 7 }));
  });

  test('carte deja imprimee sans motif : confirmation refusee', async () => {
    const id = await readyLot('user1', newCards('ETU-0001'));
    await assertFails(confirmAll('user1', id));
    assert.equal((await adminRead(`cards/${key('ETU-0001')}`)).printCount, 1);
  });

  test('reimpression avec motif : acceptee et tracee', async () => {
    const id = await readyLot('user1', [
      { value: 'ETU-0001', decision: 'reprint', reason: 'Carte perdue', at: 1 },
    ]);
    await assertSucceeds(confirmAll('user1', id));
    const event = await adminRead(`print_events/${id}_${key('ETU-0001')}`);
    assert.equal(event.kind, 'reprint');
    assert.equal(event.reason, 'Carte perdue');
    assert.equal(event.printIndex, 2);
    assert.equal((await adminRead(`cards/${key('ETU-0001')}`)).printCount, 2);
  });

  test('conflit : motif ajoute apres coup, puis confirmation acceptee', async () => {
    const id = await readyLot('user1', newCards('ETU-0001'));
    await assertFails(confirmAll('user1', id));
    // Le motif ne peut qu'être ajouté, pas modifié ni retiré.
    await assertSucceeds(
      db('user1').doc(`batches/${id}`).update({
        [`reasons.${key('ETU-0001')}`]: 'Carte abimee',
        reprintCount: 1,
        lateReasons: true,
        updatedAt: ST(),
      }),
    );
    await assertFails(
      db('user1').doc(`batches/${id}`).update({
        [`reasons.${key('ETU-0001')}`]: 'Autre motif',
        updatedAt: ST(),
      }),
    );
    await assertSucceeds(confirmAll('user1', id));
    // Motif ajouté après la sortie du PDF : à vérifier par un admin.
    assert.equal((await adminRead(`batches/${id}`)).toReview, true);
  });

  test('tentatives de contournement refusees', async () => {
    for (const option of ['skipEvent', 'skipCard', 'skipReport']) {
      const id = await readyLot('user1', newCards(`ETU-3${option.length}0`));
      await assertFails(confirmChunk('user1', id, { [option]: true }), option);
    }
    // Carte marquée sans passer par un lot.
    await assertFails(
      db('user1').doc(`cards/${key('ETU-0400')}`).set({
        idType: 'matricule', printCount: 1, firstPrintedAt: ST(), lastPrintedAt: ST(),
        lastPrintedByUid: 'user1', lastPrintedByName: 'amina_diallo',
        lastBatchId: 'inexistant', hasOperator: true,
      }),
    );
    // Remise à zéro d'une carte déjà imprimée.
    await assertFails(db('user1').doc(`cards/${key('ETU-0001')}`).update({ printCount: 0 }));
  });

  test('un autre user ne confirme pas le lot ; un admin le peut', async () => {
    const id = await readyLot('user1', newCards('ETU-0500'));
    await assertFails(confirmChunk('user2', id));
    await assertSucceeds(confirmAll('admin1', id));
  });

  test('deux operateurs ne confirment pas la meme carte inedite en parallele', async () => {
    const lot1 = await readyLot('user1', newCards('ETU-0042'));
    const lot2 = await readyLot('user2', newCards('ETU-0042'));
    const results = await Promise.allSettled([
      confirmChunk('user1', lot1),
      confirmChunk('user2', lot2),
    ]);
    assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1, JSON.stringify(results));
    assert.equal((await adminRead(`cards/${key('ETU-0042')}`)).printCount, 1);
  });
});

describe('rapports internes', () => {
  const finalReport = async (uid, batchId, ownerUid = 'user1') => ({
    expireAt: (await adminRead(`batches/${batchId}`)).expireAt,
    batchId,
    kind: 'final',
    ownerUid,
    ownerName: PROFILES[ownerUid].username,
    createdByUid: uid,
    createdAt: ST(),
    seenBy: [],
  });

  test("rapport final via transaction (comme l'app) : publie une fois", async () => {
    const id = await readyLot('user1', newCards('ETU-0610'));
    await confirmAll('user1', id);
    assert.equal(await publishFinal('user1', id), true);
    assert.equal(await publishFinal('user1', id), false);
  });

  test('rapport final : une seule fois, par le proprietaire, lot termine', async () => {
    const id = await readyLot('user1', newCards('ETU-0600'));
    await assertFails(db('user1').doc(`reports/${id}_final`).set(await finalReport('user1', id)));
    await confirmAll('user1', id);
    await assertFails(db('user2').doc(`reports/${id}_final`).set(await finalReport('user2', id)));
    await assertSucceeds(db('user1').doc(`reports/${id}_final`).set(await finalReport('user1', id)));
    // Deuxième envoi : aucun doublon possible.
    await assertFails(db('user1').doc(`reports/${id}_final`).set(await finalReport('user1', id)));
  });

  test('rapport d\'audit : impossible de le fabriquer hors confirmation', async () => {
    const id = await readyLot('user1', newCards('ETU-0601'));
    await assertFails(
      db('user1').doc(`reports/${id}_audit`).set({ ...(await finalReport('user1', id)), kind: 'audit' }),
    );
  });

  test('lecture : admins et proprietaire ; marque lu par un admin pour lui-meme', async () => {
    const id = await readyLot('user1', newCards('ETU-0602'));
    await confirmAll('user1', id);
    await assertSucceeds(db('admin1').doc(`reports/${id}_audit`).get());
    await assertSucceeds(db('user1').doc(`reports/${id}_audit`).get());
    await assertFails(db('user2').doc(`reports/${id}_audit`).get());
    await assertSucceeds(
      db('admin1').doc(`reports/${id}_audit`).update({ seenBy: FieldValue.arrayUnion('admin1') }),
    );
    await assertFails(
      db('admin1').doc(`reports/${id}_audit`).update({ seenBy: FieldValue.arrayUnion('user2') }),
    );
    await assertFails(
      db('user1').doc(`reports/${id}_audit`).update({ seenBy: FieldValue.arrayUnion('user1') }),
    );
    await assertFails(db('admin1').doc(`reports/${id}_audit`).delete());
  });

  test('flux Impression : uniquement pour un lot confirme et le bon nombre', async () => {
    const id = await readyLot('user1', newCards('ETU-0603', 'ETU-0604'));
    const entry = (count) => ({
      userId: 'user1', username: 'amina_diallo', action: 'Impression',
      details: 'Lot confirme', count, timestamp: ST(), refId: id, expireAt: lot.JOURNAL_END(),
    });
    await assertFails(db('user1').collection('activity_feed').add(entry(2)));
    await confirmAll('user1', id);
    await assertFails(db('user1').collection('activity_feed').add(entry(50)));
    await assertSucceeds(db('user1').collection('activity_feed').add(entry(2)));
  });
});

describe('sortie du PDF : tracee, datee, attribuee', () => {
  async function prepared(...values) {
    const id = newBatchId();
    await submitLot('user1', id, newCards(...values));
    await move('user1', id, 'pdf_prepare', { pdfSha256: 'a'.repeat(64) });
    return id;
  }
  const out = (id, options, uid = 'user1') => lot.recordExport(db(uid), uid, id, options);

  test('sortie acceptee ; jamais confirmee, elle reste a verifier par l\'admin', async () => {
    const id = await prepared('ETU-0700');
    await assertSucceeds(out(id));
    await assertSucceeds(out(id, { channel: 'copie' }));
    const found = await db('admin1').collection('batches').where('toReview', '==', true).limit(500).get();
    assert.deepEqual(found.docs.map((d) => d.id), [id]);
    assert.equal(found.docs[0].data().exportCount, 2);
    const events = await db('admin1').collection('export_events').limit(500).get();
    assert.equal(events.size, 2);
    assert.equal(events.docs[0].data().operatorName, 'amina_diallo');
  });

  test('sortie falsifiee ou sans evenement refusee', async () => {
    const id = await prepared('ETU-0701');
    for (const options of [
      { skipEvent: true },
      { batchPatch: { exportCount: 0 } },
      { batchPatch: { exportedKeys: [] } },
      { batchPatch: { toReview: false } },
      { eventPatch: { operatorName: 'jean_martin' } },
      { eventPatch: { cardCount: 99 } },
      { eventPatch: { createdAt: Timestamp.fromDate(new Date('2020-01-01')) } },
      { channel: 'inconnu' },
    ]) {
      await assertFails(out(id, options), JSON.stringify(options));
    }
    await assertFails(out(id, {}, 'admin1'));
    await assertFails(db('user1').collection('export_events').add({
      batchId: id, operatorUid: 'user1', operatorName: 'amina_diallo', channel: 'partage',
      cardCount: 1, pdfSha256: 'a'.repeat(64), createdAt: ST(),
    }));
  });

  test('annuler apres une sortie exige un motif, admin compris', async () => {
    const id = await prepared('ETU-0702');
    await out(id);
    for (const uid of ['user1', 'admin1']) {
      await assertFails(move(uid, id, 'annule'));
      await assertFails(move(uid, id, 'annule', { cancelReason: '      ' }));
    }
    await assertSucceeds(move('user1', id, 'annule', { cancelReason: 'Planche ratee' }));
    assert.equal((await adminRead(`batches/${id}`)).toReview, true);
  });

  test('lot confirme en entier : plus rien a verifier', async () => {
    const id = await readyLot('user1', newCards('ETU-0703'));
    await confirmAll('user1', id);
    assert.equal((await adminRead(`batches/${id}`)).toReview, false);
  });

  test('carte sortie puis retiree du lot : signalee, et nouveau PDF a tracer', async () => {
    const id = await readyLot('user1', newCards('ETU-0704', 'ETU-0705'));
    await assertSucceeds(move('user1', id, 'brouillon'));
    const smaller = batchDoc('user1', newCards('ETU-0704'));
    await assertSucceeds(move('user1', id, 'controle', {
      items: smaller.items, itemKeys: smaller.itemKeys, reasons: {}, cardCount: 1,
      reprintCount: 0, removedCount: 0, mismatchCount: 0,
    }));
    await assertSucceeds(move('user1', id, 'pdf_prepare', { pdfSha256: 'b'.repeat(64) }));
    await assertFails(move('user1', id, 'envoye_imprimerie'));
    await assertSucceeds(out(id));
    await assertSucceeds(move('user1', id, 'envoye_imprimerie'));
    await confirmAll('user1', id);
    const b = await adminRead(`batches/${id}`);
    assert.equal(b.status, 'impression_confirmee');
    assert.equal(b.toReview, true);
  });

  test('numero saisi different du numero lu : a verifier meme confirme', async () => {
    const id = newBatchId();
    await assertSucceeds(db('user1').doc(`batches/${id}`).set({
      ...batchDoc('user1', newCards('ETU-0706')), mismatchCount: 1,
    }));
    await move('user1', id, 'pdf_prepare', { pdfSha256: 'a'.repeat(64) });
    await out(id);
    await move('user1', id, 'enregistre_local');
    await confirmAll('user1', id);
    assert.equal((await adminRead(`batches/${id}`)).toReview, true);
  });

  test('verification par un admin, avec note, sur un lot termine', async () => {
    const id = await prepared('ETU-0707');
    await out(id);
    const review = (uid, note, action = 'Verification Sortie') =>
      lot.adminAction(db(uid), uid, PROFILES[uid].username, `batches/${id}`, action, id,
        { toReview: false, reviewNote: note });
    await assertFails(review('admin1', 'Planche detruite')); // lot non terminé
    await move('user1', id, 'annule', { cancelReason: 'Planche ratee' });
    await assertFails(review('user1', 'Planche detruite'));
    await assertFails(review('admin1', ''));
    await assertFails(review('admin1', 'Planche detruite', 'Blocage'));
    await assertSucceeds(review('admin1', 'Planche detruite'));
  });
});

describe('approbation des reimpressions', () => {
  const K = key('ETU-0001');
  const clients = {};
  const setOption = (uid, value) => {
    const org = layout.scope(clients[uid]);
    const doc = (p) => (p === 'ORG' ? clients[uid].doc('orgs/org-a') : org.doc(p));
    return lot.adminAction({ ...org, doc }, uid, PROFILES[uid].username, 'ORG',
      'Option Approbation', 'org-a', { reprintApproval: value });
  };

  beforeEach(async () => {
    for (const uid of Object.keys(PROFILES)) {
      clients[uid] = env.authenticatedContext(uid).firestore();
    }
    await env.withSecurityRulesDisabled((ctx) =>
      ctx.firestore().doc('orgs/org-a').set({
        name: 'A', createdAt: Timestamp.now(), updatedAt: Timestamp.now(), reprintApproval: true, ...lot.offer(),
      }));
  });

  const reprint = async (uid = 'user1') => {
    const id = newBatchId();
    await submitLot(uid, id, [{ value: 'ETU-0001', decision: 'reprint', reason: 'Carte perdue', at: 1 }]);
    return id;
  };
  const pdf = (id, uid = 'user1') => move(uid, id, 'pdf_prepare', { pdfSha256: 'a'.repeat(64) });
  const decide = (uid, id, approve, patch = {}) =>
    lot.adminAction(db(uid), uid, PROFILES[uid].username, `batches/${id}`,
      approve ? 'Approbation Reimpression' : 'Refus Reimpression', id, {
        lastDecisionKey: K,
        approvals: approve ? { [K]: 'Carte perdue' } : {},
        refusals: approve ? {} : { [K]: { reason: 'Carte perdue', note: 'Deja remise' } },
        ...patch,
      });

  test('non approuvee : ni PDF ni sortie ; approuvee : accepte', async () => {
    const id = await reprint();
    await assertFails(pdf(id));
    await assertSucceeds(decide('admin1', id, true));
    await assertSucceeds(pdf(id));
    await assertSucceeds(lot.recordExport(db('user1'), 'user1', id));
  });

  test('option activee apres la preparation : la sortie est refusee', async () => {
    const option = (value) => env.withSecurityRulesDisabled((ctx) =>
      ctx.firestore().doc('orgs/org-a').update({ reprintApproval: value }));
    await option(false);
    const id = await reprint();
    await assertSucceeds(pdf(id));
    await option(true);
    await assertFails(lot.recordExport(db('user1'), 'user1', id));
  });

  test('refusee : bloquee, avec un motif obligatoire', async () => {
    const id = await reprint();
    await assertFails(decide('admin1', id, false, {
      refusals: { [K]: { reason: 'Carte perdue', note: '' } },
    }));
    await assertSucceeds(decide('admin1', id, false));
    await assertFails(pdf(id));
  });

  test('lot sans reimpression : aucune attente', async () => {
    const id = newBatchId();
    await submitLot('user1', id, newCards('ETU-0710'));
    await assertSucceeds(pdf(id));
  });

  test("l'operateur n'approuve pas, meme s'il est admin", async () => {
    const id = await reprint();
    await assertFails(decide('user1', id, true));
    await assertFails(decide('user2', id, true));
    const own = await reprint('admin1');
    await assertFails(decide('admin1', own, true));
  });

  test('le motif approuve est celui du lot ; un autre motif redemande un accord', async () => {
    const id = await reprint();
    await assertFails(decide('admin1', id, true, { approvals: { [K]: 'Autre' } }));
    await assertFails(decide('admin1', id, true, { approvals: { [K]: 'Carte perdue', autre: 'x' } }));
    await decide('admin1', id, true);
    await move('user1', id, 'brouillon');
    await assertSucceeds(move('user1', id, 'controle', { reasons: { [K]: 'Autre motif' } }));
    await assertFails(pdf(id));
  });

  test("option : reglee par un admin avec sa trace, pas par l'operateur", async () => {
    await assertSucceeds(setOption('admin1', false));
    await assertFails(setOption('user1', false));
    await assertFails(clients.admin1.doc('orgs/org-a').update({ reprintApproval: true, updatedAt: ST() }));
    await assertFails(clients.admin1.doc('orgs/org-a').update({ name: 'Autre', updatedAt: ST() }));
  });
});

describe('duplications (cartes de visite)', () => {
  const FP = 'AB'.repeat(16);
  const event = (extra = {}, uid = 'imp1') => ({
    operatorUid: uid, operatorName: PROFILES[uid].username, copies: 12,
    fingerprint: FP, reason: 'Commande client', createdAt: ST(),
    expireAt: lot.JOURNAL_END(), ...extra,
  });

  test('imprimerie trace sa duplication ; user et valeurs invalides refuses', async () => {
    const client = db('imp1');
    const ref = client.collection('duplication_events').doc();
    await assertSucceeds(
      client.runTransaction(async (tx) => {
        tx.set(ref, event());
        tx.set(client.collection('activity_feed').doc(), {
          userId: 'imp1', username: 'fatou_ndiaye', action: 'Duplication',
          details: '12 copies', count: 12, timestamp: ST(), refId: ref.id,
          expireAt: lot.JOURNAL_END(),
        });
      }),
    );
    await assertFails(db('user1').collection('duplication_events').add(event({}, 'user1')));
    const { fingerprint, ...noFingerprint } = event();
    const { reason, ...noReason } = event();
    for (const bad of [event({ copies: 31 }), event({ reason: '  ' }),
      event({ fingerprint: 'abc' }), noFingerprint, noReason]) {
      await assertFails(client.collection('duplication_events').add(bad));
    }
    await assertFails(client.doc(`duplication_events/${ref.id}`).update({ copies: 1 }));
  });

  test("image deja connue comme carte d'etudiant : refusee, meme pour un admin", async () => {
    const id = newBatchId();
    await submitLot('user1', id, newCards('ETU-0800'));
    const { cardsExpireAt } = await adminRead(`batches/${id}`);
    const image = db('user1').doc(`student_images/${FP}`);
    await assertFails(image.set({ batchId: id, createdAt: ST(), expireAt: lot.inDays(1) }));
    await assertSucceeds(image.set({ batchId: id, createdAt: ST(), expireAt: cardsExpireAt }));
    await assertFails(db('imp1').collection('duplication_events').add(event()));
    await assertFails(db('admin1').collection('duplication_events').add(event({}, 'admin1')));
    await assertFails(db('admin1').doc(`student_images/${FP}`).delete());
  });

  test("image connue par l'historique des impressions : refusee", async () => {
    await env.withSecurityRulesDisabled((ctx) =>
      layout.scope(ctx.firestore()).doc(`cards/empreinte_${FP}`).set({ printCount: 1 }));
    await assertFails(db('imp1').collection('duplication_events').add(event()));
  });

  test('validation du plus grand lot (200 images) : dans les limites de Firestore', async () => {
    const client = db('user1');
    const id = newBatchId();
    const values = Array.from({ length: 200 }, (_, i) => `ETU-9${String(i).padStart(3, '0')}`);
    await assertSucceeds(client.runTransaction(async (tx) => {
      await tx.get(client.doc(`batches/${id}`));
      const doc = batchDoc('user1', newCards(...values));
      tx.set(client.doc(`batches/${id}`), doc);
      values.forEach((_, i) => tx.set(
        client.doc(`student_images/${i.toString(16).toUpperCase().padStart(32, '0')}`),
        { batchId: id, createdAt: ST(), expireAt: doc.cardsExpireAt }));
    }));
  });
});

describe('journaux : aucun effacement, meme anciens, meme par un admin', () => {
  test('suppression et effacement de l\'operateur refuses', async () => {
    const old = Timestamp.fromMillis(Date.now() - 130 * 24 * 3600 * 1000);
    const docs = ['batches/vieux', 'print_events/vieux', 'reports/vieux', 'export_events/vieux',
      'duplication_events/vieux', 'activity_feed/vieux'];
    const card = `cards/${key('ETU-0900')}`;
    await env.withSecurityRulesDisabled(async (ctx) => {
      const store = layout.scope(ctx.firestore());
      for (const doc of docs) {
        await store.doc(doc).set({ ownerUid: 'user1', status: 'annule', updatedAt: old, createdAt: old, timestamp: old });
      }
      await store.doc(card).set({ printCount: 2, lastPrintedAt: old, lastPrintedByUid: 'user1', hasOperator: true });
    });
    for (const uid of ['admin1', 'user1']) {
      for (const doc of docs) await assertFails(db(uid).doc(doc).delete(), doc);
      await assertFails(db(uid).doc(card).update({
        hasOperator: false, lastPrintedByUid: FieldValue.delete(),
      }));
    }
  });
});

};
