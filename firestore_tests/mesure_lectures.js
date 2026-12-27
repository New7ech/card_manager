// Lectures Firestore d'une journée type, sur l'émulateur (outil, pas un test) :
//   firebase emulators:exec --only firestore --project demo-card-manager "node firestore_tests/mesure_lectures.js"
//
// Mesuré : documents rendus par les requêtes de l'application (1 au minimum
// par requête, comme la facturation). Calculé : documents consultés par les
// règles, comptés une fois par opération d'après firestore.rules ; Firestore
// ne les expose pas. Sans cache local : chaque ouverture relit tout.
const { orgs, scopeTo } = require('./layouts');
const lot = require('./lot_client');
const { ST, offer, newBatchId, batchDoc, newCards, inDays, JOURNAL_END } = lot;

// Hypothèses de l'audit : organisation moyenne, 100 cartes par jour.
const DAY = { operators: 4, lots: 5, cards: 20, duplications: 3, dashboards: 3, myBatches: 5, menus: 2 };
const WORKING_DAYS = 10; // Dans la fenêtre de 14 jours du tableau de bord.

(async () => {
  const env = await orgs.initialize();
  const totals = {};
  const add = (label, documents, rules = 0) => {
    totals[label] ??= { documents: 0, regles: 0 };
    totals[label].documents += documents;
    totals[label].regles += rules;
  };
  const org = (uid) => scopeTo('org-a', env.authenticatedContext(uid).firestore());

  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const a = scopeTo('org-a', ctx.firestore());
    await a.org.set({ name: 'A', createdAt: ST(), updatedAt: ST(), ...offer() });
    await a.doc('users/chef').set({ uid: 'chef', username: 'chef', role: 'admin', status: 'active' });
    for (let i = 0; i < DAY.operators; i++) {
      await a.doc(`users/op${i}`).set({ uid: `op${i}`, username: `op${i}`, role: 'user', status: 'active' });
    }
    await a.doc('users/imp').set({ uid: 'imp', username: 'imp', role: 'imprimerie', status: 'active' });
    for (let d = 1; d <= WORKING_DAYS; d++) {
      for (let i = 0; i < DAY.lots; i++) {
        await a.doc(`batches/${newBatchId()}`).set({
          ...batchDoc(`op${i % DAY.operators}`, 'op', newCards(`V-${d}-${i}`)),
          status: 'impression_confirmee', confirmedAt: inDays(-d),
        });
      }
      for (let i = 0; i < DAY.duplications; i++) {
        await a.collection('duplication_events').add({ operatorUid: 'imp', copies: 5, createdAt: inDays(-d) });
      }
    }
    for (let i = 0; i < 20; i++) await a.collection('activity_feed').add({ timestamp: inDays(-1), userId: 'x' });
  });

  /** Requête : documents rendus (1 au moins) + la fiche lue par les règles. */
  const list = async (label, query) => add(label, Math.max(1, (await query.get()).size), 1);
  const get = async (label, ref) => { await ref.get(); add(label, 1, 1); };

  /** Client qui compte les lectures faites dans ses transactions. */
  const counting = (uid, label) => {
    const c = org(uid);
    return { ...c, runTransaction: (fn) => c.runTransaction((tx) => fn({
      get: (ref) => { add(label, 1, 1); return tx.get(ref); },
      set: (...x) => tx.set(...x), update: (...x) => tx.update(...x),
    })) };
  };

  for (let i = 0; i < DAY.lots; i++) {
    const uid = `op${i % DAY.operators}`;
    const id = newBatchId();
    const values = Array.from({ length: DAY.cards }, (_, n) => `J-${i}-${n}`);
    const c = counting(uid, 'lots');
    for (const v of values) await get('lots', c.doc(`cards/${lot.key(v)}`)); // Historique.
    await c.runTransaction(async (tx) => {
      await tx.get(c.doc(`batches/${id}`));
      await tx.get(c.org);
      await tx.get(c.doc(`usage/${lot.usageIdOf(offer())}`));
      tx.set(c.doc(`batches/${id}`), batchDoc(uid, uid, newCards(...values)));
    });
    // Règles : lot = fiche, organisation, compteur ; chaque empreinte d'image
    // (écrite par l'application, pas ici) = fiche, lot.
    add('lots', 0, 3 + 2 * DAY.cards);
    const move = async (status, extra = {}) => {
      await c.runTransaction(async (tx) => {
        await tx.get(c.doc(`batches/${id}`));
        tx.update(c.doc(`batches/${id}`), { status, updatedAt: ST(), ...extra });
      });
      add('lots', 0, 1);
    };
    await move('pdf_prepare', { pdfSha256: 'a'.repeat(64) });
    await lot.recordExport(c, uid, id);
    // Règles : lot (fiche, événement avant et après, compteur), événement
    // (fiche, lot), compteur (fiche, organisation, lot avant et après).
    add('lots', 0, 4 + 2 + 4);
    await move('envoye_imprimerie');
    for (let left = DAY.cards; left > 0; left -= 6) {
      const n = Math.min(6, left);
      await lot.confirmChunk(c, uid, id);
      // Règles, par écriture : lot (fiche, événements, rapport), cartes et
      // événements (fiche, lot avant et après, document lié), rapport.
      add('lots', 0, 1 + n + (left <= 6 ? 1 + 2 : 0) + n * 4 + n * 4);
    }
    const audit = c.doc(`reports/${id}_final`);
    await audit.get(); add('lots', 1, 1);
    // Journal « Impression » : organisation lue ; règles : fiche, organisation, lot.
    await c.org.get(); add('lots', 1, 1 + 3);
  }
  for (let i = 0; i < DAY.dashboards; i++) {
    const c = org('chef');
    const since = inDays(-14);
    await list('tableau de bord', c.collection('users').limit(200));
    await list('tableau de bord', c.collection('batches').where('status', '==', 'impression_confirmee')
      .where('confirmedAt', '>=', since).orderBy('confirmedAt', 'desc').limit(500));
    await list('tableau de bord', c.collection('duplication_events')
      .where('createdAt', '>=', since).orderBy('createdAt', 'desc').limit(500));
    await list('tableau de bord', c.collection('activity_feed').orderBy('timestamp', 'desc').limit(20));
    await get('tableau de bord', c.org);
    await get('tableau de bord', c.doc(`usage/${lot.usageIdOf(offer())}`));
  }
  for (let o = 0; o < DAY.operators; o++) {
    const c = org(`op${o}`);
    for (let i = 0; i < DAY.myBatches; i++) {
      await list('mes lots', c.collection('batches').where('ownerUid', '==', `op${o}`)
        .where('status', 'in', ['brouillon', 'controle', 'pdf_prepare', 'enregistre_local', 'envoye_imprimerie', 'confirmation_en_cours'])
        .orderBy('updatedAt', 'desc').limit(20));
    }
    for (let i = 0; i < DAY.menus; i++) {
      await get('menu', c.org);
      await get('menu', c.doc(`usage/${lot.usageIdOf(offer())}`));
      await get('menu', c.doc(`users/op${o}`));
    }
  }
  for (let i = 0; i < DAY.duplications; i++) {
    const c = org('imp');
    await c.org.get();
    await c.collection('duplication_events').add({
      operatorUid: 'imp', operatorName: 'imp', copies: 2, createdAt: ST(), fingerprint: 'AB'.repeat(16),
      reason: 'Commande client', expireAt: JOURNAL_END(),
    });
    // Image déjà connue ? puis règles : événement (4) et journal (3).
    add('cartes de visite', 2, 2 + 4 + 3);
  }

  const rows = Object.fromEntries(Object.entries(totals).map(([k, t]) => [k, { ...t, total: t.documents + t.regles }]));
  const sum = (f) => Object.values(rows).reduce((n, r) => n + r[f], 0);
  rows.TOTAL = { documents: sum('documents'), regles: sum('regles'), total: sum('total') };
  console.table(rows);
  await env.cleanup();
})().catch((e) => { console.error(e); process.exit(1); });
