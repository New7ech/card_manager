// Cycle de vie des lots sans serveur (formule Spark) : les écritures sont
// faites comme par l'application (transactions client) et validées par les
// règles. Comptes et matricules fictifs.
const { describe, test, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app');
require('firebase/compat/firestore');

const { FieldValue, Timestamp } = firebase.firestore;
const ST = () => FieldValue.serverTimestamp();

const PROFILES = {
  admin1: { role: 'admin', status: 'active', username: 'admin_un' },
  user1: { role: 'user', status: 'active', username: 'amina_diallo' },
  user2: { role: 'user', status: 'active', username: 'jean_martin' },
  imp1: { role: 'imprimerie', status: 'active', username: 'fatou_ndiaye' },
};

let env;
const db = (uid) => env.authenticatedContext(uid).firestore();
const key = (value) => `matricule_${encodeURIComponent(value)}`;

let counter = 0;
function newBatchId() {
  counter++;
  return `Lot${String(counter).padStart(4, '0')}${'x'.repeat(13)}`.slice(0, 20);
}

/** Document de lot tel que l'application le crée (validation). */
function batchDoc(uid, items) {
  const toPrint = items.filter((i) => i.decision !== 'removed');
  const reasons = {};
  for (const i of items) if (i.decision === 'reprint') reasons[key(i.value)] = i.reason;
  return {
    ownerUid: uid,
    ownerName: PROFILES[uid].username,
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
    createdAt: ST(),
    updatedAt: ST(),
  };
}

const newCards = (...values) => values.map((value) => ({ value, decision: 'new' }));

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
    });
    return true;
  });
}

/** Lot validé puis « envoyé à l'imprimerie », prêt à être confirmé. */
async function readyLot(uid, items) {
  const batchId = newBatchId();
  await assertSucceeds(submitLot(uid, batchId, items));
  await assertSucceeds(move(uid, batchId, 'pdf_prepare', { pdfSha256: 'a'.repeat(64) }));
  await assertSucceeds(move(uid, batchId, 'envoye_imprimerie'));
  return batchId;
}

/**
 * Un paquet de confirmation, comme BatchService le fait : relit le lot et
 * les cartes dans la transaction, écrit carte + événement par carte, puis
 * le lot (et le rapport d'audit au dernier paquet).
 */
async function confirmChunk(actorUid, batchId, options = {}) {
  const { size = 6, skipEvent, skipCard, skipReport, client = db(actorUid) } = options;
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
      if (!skipReport) {
        tx.set(client.doc(`reports/${batchId}_audit`), {
          batchId,
          kind: 'audit',
          ownerUid: b.ownerUid,
          ownerName: b.ownerName,
          createdByUid: actorUid,
          createdAt: ST(),
          seenBy: [],
        });
      }
    }
    tx.update(batchRef, update);
    return complete;
  });
}

async function confirmAll(actorUid, batchId) {
  while (!(await confirmChunk(actorUid, batchId))) {
    // Paquet suivant.
  }
}

async function adminRead(docPath) {
  let data;
  await env.withSecurityRulesDisabled(async (ctx) => {
    const snap = await ctx.firestore().doc(docPath).get();
    data = snap.exists ? snap.data() : null;
  });
  return data;
}

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-card-manager',
    firestore: {
      rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8'),
      host: '127.0.0.1',
      port: 8080,
    },
  });
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const store = ctx.firestore();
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
  });

  test('tentatives de contournement refusees', async () => {
    for (const option of ['skipEvent', 'skipCard', 'skipReport']) {
      const id = await readyLot('user1', newCards(`ETU-3${option.length}0${counter}`));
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
  const finalReport = (uid, batchId, ownerUid = 'user1') => ({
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
    await assertFails(db('user1').doc(`reports/${id}_final`).set(finalReport('user1', id)));
    await confirmAll('user1', id);
    await assertFails(db('user2').doc(`reports/${id}_final`).set(finalReport('user2', id)));
    await assertSucceeds(db('user1').doc(`reports/${id}_final`).set(finalReport('user1', id)));
    // Deuxième envoi : aucun doublon possible.
    await assertFails(db('user1').doc(`reports/${id}_final`).set(finalReport('user1', id)));
  });

  test('rapport d\'audit : impossible de le fabriquer hors confirmation', async () => {
    const id = await readyLot('user1', newCards('ETU-0601'));
    await assertFails(
      db('user1').doc(`reports/${id}_audit`).set({ ...finalReport('user1', id), kind: 'audit' }),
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
      details: 'Lot confirme', count, timestamp: ST(), refId: id,
    });
    await assertFails(db('user1').collection('activity_feed').add(entry(2)));
    await confirmAll('user1', id);
    await assertFails(db('user1').collection('activity_feed').add(entry(50)));
    await assertSucceeds(db('user1').collection('activity_feed').add(entry(2)));
  });
});

describe('duplications (cartes de visite)', () => {
  test('imprimerie trace sa duplication ; user et copies invalides refuses', async () => {
    const client = db('imp1');
    const ref = client.collection('duplication_events').doc();
    await assertSucceeds(
      client.runTransaction(async (tx) => {
        tx.set(ref, { operatorUid: 'imp1', operatorName: 'fatou_ndiaye', copies: 12, createdAt: ST() });
        tx.set(client.collection('activity_feed').doc(), {
          userId: 'imp1', username: 'fatou_ndiaye', action: 'Duplication',
          details: '12 copies', count: 12, timestamp: ST(), refId: ref.id,
        });
      }),
    );
    await assertFails(
      db('user1').collection('duplication_events').add({
        operatorUid: 'user1', operatorName: 'amina_diallo', copies: 2, createdAt: ST(),
      }),
    );
    await assertFails(
      client.collection('duplication_events').add({
        operatorUid: 'imp1', operatorName: 'fatou_ndiaye', copies: 31, createdAt: ST(),
      }),
    );
    await assertFails(client.doc(`duplication_events/${ref.id}`).update({ copies: 1 }));
  });
});

describe('retention (4 mois)', () => {
  const old = () => Timestamp.fromMillis(Date.now() - 130 * 24 * 3600 * 1000);

  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const store = ctx.firestore();
      await store.doc('batches/vieux').set({ ownerUid: 'user1', status: 'annule', updatedAt: old() });
      await store.doc('batches/recent').set({ ownerUid: 'user1', status: 'annule', updatedAt: Timestamp.now() });
      await store.doc('print_events/vieux').set({ operatorUid: 'user1', createdAt: old() });
      await store.doc('print_events/recent').set({ operatorUid: 'user1', createdAt: Timestamp.now() });
      await store.doc('reports/vieux').set({ ownerUid: 'user1', createdAt: old() });
      await store.doc('duplication_events/vieux').set({ operatorUid: 'imp1', createdAt: old() });
      await store.doc('activity_feed/vieux').set({ userId: 'user1', timestamp: old() });
      await store.doc(`cards/${key('ETU-0900')}`).set({
        idType: 'matricule', printCount: 2, lastPrintedAt: old(),
        lastPrintedByUid: 'user1', lastPrintedByName: 'amina_diallo',
        lastBatchId: 'vieux', hasOperator: true,
      });
    });
  });

  test('un admin purge le detail de plus de 4 mois, jamais le recent', async () => {
    const admin = db('admin1');
    for (const doc of ['batches/vieux', 'print_events/vieux', 'reports/vieux',
      'duplication_events/vieux', 'activity_feed/vieux']) {
      await assertSucceeds(admin.doc(doc).delete());
    }
    await assertFails(admin.doc('batches/recent').delete());
    await assertFails(admin.doc('print_events/recent').delete());
  });

  test('un non-admin ne purge rien', async () => {
    await assertFails(db('user1').doc('print_events/vieux').delete());
    await assertFails(db('user1').doc('batches/vieux').delete());
  });

  test('trace minimale : operateur efface, nombre et date conserves', async () => {
    const admin = db('admin1');
    await assertFails(
      admin.doc(`cards/${key('ETU-0001')}`).update({
        hasOperator: false,
        lastPrintedByUid: FieldValue.delete(),
        lastPrintedByName: FieldValue.delete(),
        lastBatchId: FieldValue.delete(),
      }),
    );
    await assertSucceeds(
      admin.doc(`cards/${key('ETU-0900')}`).update({
        hasOperator: false,
        lastPrintedByUid: FieldValue.delete(),
        lastPrintedByName: FieldValue.delete(),
        lastBatchId: FieldValue.delete(),
      }),
    );
    await assertFails(admin.doc(`cards/${key('ETU-0900')}`).update({ printCount: 0 }));
  });
});
