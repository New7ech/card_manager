// Isolation : aucun acteur extérieur n'accède aux données de l'organisation A.
//
// Matrice : chaque collection × lecture, liste, création, modification,
// suppression × chaque acteur. Les données envoyées seraient ACCEPTÉES d'un
// membre de A quand une écriture directe est possible : un refus vient donc
// de l'isolation, pas d'un document mal formé.
const { describe, test } = require('node:test');
const assert = require('node:assert/strict');
const firebase = require('firebase/compat/app');
const { readRules, initialize, scopeTo } = require('./layouts');
const { ST, key, newBatchId, batchDoc, newCards, confirmChunk, recordExport, offer, usageIdOf, JOURNAL_END, CARD_END } = require('./lot_client');

const { Timestamp } = firebase.firestore;
const RULES = readRules('firestore.rules');
const DAY = 24 * 3600 * 1000;
const old = () => Timestamp.fromMillis(Date.now() - 130 * DAY);
const inDays = (n) => Timestamp.fromMillis(Date.now() + n * DAY);

const OUTSIDERS = {
  'operateur de B': 'opB',
  'admin de B': 'adminB',
  'imprimerie de B': 'impB',
  'sans organisation': 'libre',
  'admin de A bloque': 'bloqueA',
  'admin de A supprime': 'supprimeA',
  'super-admin': 'plateforme',
  anonyme: null,
};

const MEMBERS = {
  'org-a': {
    adminA: ['admin', 'active'],
    opA: ['user', 'active'],
    impA: ['imprimerie', 'active'],
    bloqueA: ['admin', 'blocked'],
    supprimeA: ['admin', 'deleted'],
  },
  'org-b': {
    adminB: ['admin', 'active'],
    opB: ['user', 'active'],
    impB: ['imprimerie', 'active'],
  },
};

const LOT = 'LotDejaPresentDansA0';
const FREE_CODE = 'ABCDEFGH2345';

/** Même contenu dans A et dans B, dont la même carte (A3). */
async function seed(env) {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const store = ctx.firestore();
    await store.doc('platform_admins/plateforme').set({});
    for (const [orgId, members] of Object.entries(MEMBERS)) {
      const org = scopeTo(orgId, store);
      const op = orgId === 'org-a' ? 'opA' : 'opB';
      await store.doc(`orgs/${orgId}`).set({ name: orgId, createdAt: old(), updatedAt: old(), ...offer() });
      await org.doc(`usage/${usageIdOf(offer())}`).set({ exported: 3, updatedAt: old() });
      await org.doc('offer_events/vieux').set({ ...offer(), byUid: 'plateforme', createdAt: old() });
      for (const [uid, [role, status]] of Object.entries(members)) {
        await store.doc(`users/${uid}`).set({ orgId, createdAt: old() });
        await org.doc(`members/${uid}`).set({ uid, username: uid.toLowerCase(), role, status });
        await org.doc(`usernames/${uid.toLowerCase()}`).set({ uid });
      }
      await org.doc(`batches/${LOT}`).set({
        ...batchDoc(op, op.toLowerCase(), newCards('ETU-0001')),
        status: 'envoye_imprimerie',
        pdfSha256: 'a'.repeat(64),
        updatedAt: old(),
      });
      await org.doc('export_events/vieux').set({ operatorUid: op, batchId: LOT, createdAt: old() });
      await org.doc(`student_images/${'0'.repeat(32)}`).set({ batchId: LOT, createdAt: old() });
      await org.doc(`cards/${key('ETU-0001')}`).set({
        idType: 'matricule', printCount: 1, firstPrintedAt: old(), lastPrintedAt: old(),
        lastPrintedByUid: op, lastPrintedByName: op.toLowerCase(), lastBatchId: 'x', hasOperator: true,
      });
      await org.doc('print_events/vieux').set({ operatorUid: op, createdAt: old() });
      await org.doc('duplication_events/vieux').set({ operatorUid: op, copies: 2, createdAt: old() });
      await org.doc('reports/vieux').set({ ownerUid: op, createdAt: old(), seenBy: [] });
      await org.doc('activity_feed/vieux').set({ userId: op, timestamp: old() });
      await org.doc(`invitations/${FREE_CODE}`).set({
        role: 'user', createdByUid: 'x', createdAt: old(), expiresAt: inDays(5),
        usedByUid: null, usedAt: null,
      });
    }
  });
}

/** Nom affiché de l'acteur dans SA fiche de membre, pour un document valide. */
const nameOf = (uid) => (uid ?? 'anonyme').toLowerCase();

/** [document existant, création plausible, modification, champ de requête]. */
const COLLECTIONS = {
  members: {
    existing: 'opA',
    create: (uid) => [uid ?? 'x', {
      uid: uid ?? 'x', username: nameOf(uid), role: 'user', status: 'active',
      inviteCode: FREE_CODE, createdAt: ST(),
    }],
    update: { status: 'blocked' },
    mine: 'uid',
  },
  usernames: {
    existing: 'opa',
    create: (uid) => ['nouveau', { uid: uid ?? 'x' }],
    update: { uid: 'autre' },
    mine: 'uid',
  },
  invitations: {
    existing: FREE_CODE,
    create: (uid) => ['ZZZZZZZZ2222', {
      role: 'admin', createdByUid: uid ?? 'x', createdAt: ST(), expiresAt: inDays(6),
      usedByUid: null, usedAt: null,
    }],
    update: (uid) => ({ usedByUid: uid ?? 'x', usedAt: ST() }),
    mine: 'createdByUid',
  },
  batches: {
    existing: LOT,
    create: (uid) => [newBatchId(), batchDoc(uid ?? 'x', nameOf(uid), newCards('ETU-0777'))],
    update: { status: 'annule', updatedAt: ST() },
    mine: 'ownerUid',
  },
  cards: {
    existing: key('ETU-0001'),
    create: (uid) => [key('ETU-0888'), {
      idType: 'matricule', printCount: 1, firstPrintedAt: ST(), lastPrintedAt: ST(),
      lastPrintedByUid: uid ?? 'x', lastPrintedByName: nameOf(uid), lastBatchId: LOT, hasOperator: true,
      expireAt: CARD_END(),
    }],
    update: {
      hasOperator: false,
      lastPrintedByUid: firebase.firestore.FieldValue.delete(),
      lastPrintedByName: firebase.firestore.FieldValue.delete(),
      lastBatchId: firebase.firestore.FieldValue.delete(),
    },
    mine: 'lastPrintedByUid',
  },
  print_events: {
    existing: 'vieux',
    create: (uid) => [`${LOT}_${key('ETU-0001')}`, {
      batchId: LOT, cardKey: key('ETU-0001'), idType: 'matricule', value: 'ETU-0001', kind: 'print',
      reason: '', printIndex: 1, operatorUid: 'opA', operatorName: 'opa', confirmedByUid: uid ?? 'x',
      createdAt: ST(), expireAt: JOURNAL_END(),
    }],
    update: { reason: 'modifie' },
    mine: 'operatorUid',
  },
  duplication_events: {
    existing: 'vieux',
    create: (uid) => ['nouveau', {
      operatorUid: uid ?? 'x', operatorName: nameOf(uid), copies: 2, createdAt: ST(),
      fingerprint: 'AB'.repeat(16), reason: 'Commande client', expireAt: JOURNAL_END(),
    }],
    update: { copies: 1 },
    mine: 'operatorUid',
  },
  export_events: {
    existing: 'vieux',
    create: (uid) => ['nouveau', {
      batchId: LOT, operatorUid: uid ?? 'x', operatorName: nameOf(uid), channel: 'partage',
      cardCount: 1, pdfSha256: 'a'.repeat(64), createdAt: ST(), expireAt: JOURNAL_END(),
    }],
    update: { channel: 'copie' },
    mine: 'operatorUid',
  },
  student_images: {
    existing: '0'.repeat(32),
    create: () => ['1'.repeat(32), { batchId: LOT, createdAt: ST(), expireAt: CARD_END() }],
    update: { createdAt: ST() },
    mine: 'batchId',
  },
  reports: {
    existing: 'vieux',
    create: (uid) => [`${LOT}_final`, {
      batchId: LOT, kind: 'final', ownerUid: 'opA', ownerName: 'opa', createdByUid: uid ?? 'x',
      createdAt: ST(), seenBy: [], expireAt: JOURNAL_END(),
    }],
    update: (uid) => ({ seenBy: [uid ?? 'x'] }),
    mine: 'ownerUid',
  },
  usage: {
    existing: usageIdOf(offer()),
    create: () => ['offre-202612010000', {
      exported: 1, lastBatchId: LOT, lastExportId: 'x', updatedAt: ST(),
    }],
    update: { exported: 0, updatedAt: ST() },
    mine: 'lastBatchId',
  },
  offer_events: {
    existing: 'vieux',
    create: (uid) => ['nouveau', { ...offer(), byUid: uid ?? 'x', createdAt: ST() }],
    update: { suspended: true },
    mine: 'byUid',
  },
  activity_feed: {
    existing: 'vieux',
    create: (uid) => ['nouveau', {
      userId: uid ?? 'x', username: nameOf(uid), action: 'OCR', details: '', count: 1, timestamp: ST(),
      expireAt: JOURNAL_END(),
    }],
    update: { count: 99 },
    mine: 'userId',
  },
};

const client = (env, uid) =>
  (uid ? env.authenticatedContext(uid) : env.unauthenticatedContext()).firestore();

async function allowed(operation) {
  try {
    await operation();
    return true;
  } catch (e) {
    // Toute autre erreur est un défaut du test, pas un refus.
    if (e.code === 'permission-denied') return false;
    throw e;
  }
}

/** Opérations ACCEPTÉES dans A pour cet acteur : « collection.operation ». */
async function accessTo(env, uid) {
  await seed(env);
  const store = client(env, uid);
  const org = scopeTo('org-a', store);
  const found = [];
  const check = async (name, operation) => {
    if (await allowed(operation)) found.push(name);
  };
  const values = (v) => (typeof v === 'function' ? v(uid) : v);

  await check('orgs.get', () => store.doc('orgs/org-a').get());
  await check('orgs.update', () => store.doc('orgs/org-a').update({ name: 'Pirate', updatedAt: ST() }));
  await check('orgs.delete', () => store.doc('orgs/org-a').delete());
  for (const [name, c] of Object.entries(COLLECTIONS)) {
    const [newId, data] = c.create(uid);
    await check(`${name}.get`, () => org.doc(`${name}/${c.existing}`).get());
    await check(`${name}.get inexistant`, () => org.doc(`${name}/INEXISTANT`).get());
    await check(`${name}.list`, () => org.collection(name).limit(500).get());
    await check(`${name}.list filtree`, () =>
      org.collection(name).where(c.mine, '==', uid ?? 'x').limit(500).get());
    await check(`${name}.create`, () => org.doc(`${name}/${newId}`).set(data));
    await check(`${name}.update`, () => org.doc(`${name}/${c.existing}`).update(values(c.update)));
    await check(`${name}.delete`, () => org.doc(`${name}/${c.existing}`).delete());
  }
  await check('sortie du lot de A', () => recordExport(org, uid ?? 'x', LOT));
  await check('confirmation du lot de A', () => confirmChunk(org, uid ?? 'x', LOT));
  return found;
}

async function withRules(rules, body) {
  const env = await initialize(rules);
  try {
    return await body(env);
  } finally {
    await env.cleanup();
  }
}

// Seuls accès voulus de l'extérieur. Lire une invitation suppose d'en
// connaître le code ; elle ne contient aucune donnée personnelle.
const INVITE_READ = ['invitations.get', 'invitations.get inexistant'];
const EXPECTED = {
  // Facturation : offre et nombre de cartes sorties, sans numéro ni nom.
  'super-admin': ['orgs.get', 'orgs.update', ...INVITE_READ, 'invitations.create',
    'usage.get', 'usage.get inexistant', 'usage.list', 'usage.list filtree',
    'offer_events.get', 'offer_events.get inexistant', 'offer_events.list', 'offer_events.list filtree'],
  anonyme: [],
};

describe('isolation : acces exterieurs a A', () => {
  for (const [label, uid] of Object.entries(OUTSIDERS)) {
    test(label, () =>
      withRules(RULES, async (env) => {
        assert.deepEqual(await accessTo(env, uid), EXPECTED[label] ?? INVITE_READ);
      }));
  }

  test('temoin : un admin de A a bien acces avec les memes donnees', () =>
    withRules(RULES, async (env) => {
      const found = await accessTo(env, 'adminA');
      for (const name of ['orgs.get', 'members.list', 'invitations.create', 'batches.create',
        'batches.update', 'cards.list', 'export_events.list',
        'duplication_events.create', 'reports.update', 'activity_feed.create']) {
        assert.ok(found.includes(name), `${name} attendu : ${found}`);
      }
      for (const name of ['orgs.update', 'orgs.delete', 'cards.create', 'cards.update', 'cards.delete',
        'print_events.delete', 'batches.delete', 'reports.delete', 'activity_feed.delete',
        'export_events.create', 'export_events.delete', 'student_images.delete',
        'usage.create', 'usage.update', 'usage.delete', 'offer_events.create', 'offer_events.update',
        'offer_events.delete', 'print_events.create', 'print_events.update', 'members.delete']) {
        assert.ok(!found.includes(name), `${name} interdit`);
      }
    }));
});

describe('isolation : contre-epreuve', () => {
  // On retire volontairement le contrôle : les droits viennent alors de
  // l'organisation de l'appelant, et non de celle du chemin.
  test('sans le controle d\'organisation, la matrice detecte la fuite', async () => {
    const target = '/documents/orgs/$(orgId)/members/$(userId);';
    assert.equal(RULES.split(target).length, 2, 'repere unique attendu');
    const broken = RULES.replace(
      target,
      '/documents/orgs/$(get(/databases/$(database)/documents/users/$(userId)).data.orgId)/members/$(userId);',
    );
    await withRules(broken, async (env) => {
      const found = await accessTo(env, 'adminB');
      for (const name of ['members.list', 'batches.list', 'batches.create', 'cards.list',
        'print_events.list', 'reports.list', 'activity_feed.list']) {
        assert.ok(found.includes(name), `fuite non detectee : ${name}`);
      }
    });
  });
});

describe('isolation : references et requetes croisees', () => {
  test('meme carte dans A et B : deux historiques independants', () =>
    withRules(RULES, async (env) => {
      await seed(env);
      const opB = scopeTo('org-b', client(env, 'opB'));
      const id = newBatchId();
      await opB.doc(`batches/${id}`).set(batchDoc('opB', 'opb', newCards('ETU-5000')));
      await opB.doc(`batches/${id}`).update({
        status: 'pdf_prepare', pdfSha256: 'a'.repeat(64), updatedAt: ST(),
      });
      await recordExport(opB, 'opB', id);
      await opB.doc(`batches/${id}`).update({ status: 'envoye_imprimerie', updatedAt: ST() });
      assert.equal(await confirmChunk(opB, 'opB', id), true);
      const inA = await scopeTo('org-a', client(env, 'opA')).doc(`cards/${key('ETU-5000')}`).get();
      assert.equal(inA.exists, false);
    }));

  test('un document de A ne peut pas s\'appuyer sur un lot de B', () =>
    withRules(RULES, async (env) => {
      await seed(env);
      const onlyInB = newBatchId();
      await env.withSecurityRulesDisabled((ctx) =>
        scopeTo('org-b', ctx.firestore()).doc(`batches/${onlyInB}`).set({
          ...batchDoc('opA', 'opa', newCards('ETU-6000')),
          status: 'impression_confirmee',
          confirmedKeys: [key('ETU-6000')],
        }));
      const opA = scopeTo('org-a', client(env, 'opA'));
      const card = {
        idType: 'matricule', printCount: 1, firstPrintedAt: ST(), lastPrintedAt: ST(),
        lastPrintedByUid: 'opA', lastPrintedByName: 'opa', lastBatchId: onlyInB, hasOperator: true,
      };
      const event = {
        batchId: onlyInB, cardKey: key('ETU-6000'), idType: 'matricule', value: 'ETU-6000',
        kind: 'print', reason: '', printIndex: 1, operatorUid: 'opA', operatorName: 'opa',
        confirmedByUid: 'opA', createdAt: ST(),
      };
      const report = {
        batchId: onlyInB, kind: 'final', ownerUid: 'opA', ownerName: 'opa', createdByUid: 'opA',
        createdAt: ST(), seenBy: [],
      };
      const feed = {
        userId: 'opA', username: 'opa', action: 'Impression', details: '', count: 1,
        timestamp: ST(), refId: onlyInB,
      };
      assert.equal(await allowed(() => opA.runTransaction(async (tx) => {
        tx.set(opA.doc(`cards/${key('ETU-6000')}`), card);
        tx.set(opA.doc(`print_events/${onlyInB}_${key('ETU-6000')}`), event);
      })), false);
      assert.equal(await allowed(() => opA.doc(`reports/${onlyInB}_final`).set(report)), false);
      assert.equal(await allowed(() => opA.doc('activity_feed/croise').set(feed)), false);
    }));

  test('requete sur toutes les organisations a la fois : refusee pour tous', () =>
    withRules(RULES, async (env) => {
      await seed(env);
      for (const uid of ['adminA', 'opA', 'adminB', 'plateforme', 'libre', null]) {
        const store = client(env, uid);
        for (const [name, c] of Object.entries(COLLECTIONS)) {
          assert.equal(await allowed(() => store.collectionGroup(name).get()), false, `${uid} ${name}`);
          assert.equal(
            await allowed(() => store.collectionGroup(name).where(c.mine, '==', uid ?? 'x').get()),
            false, `${uid} ${name} filtree`);
        }
        assert.equal(await allowed(() => store.collection('users').limit(500).get()), false);
        assert.equal(await allowed(() => store.collection('platform_admins').limit(500).get()), false);
      }
    }));

  test('anciennes collections a la racine : fermees', () =>
    withRules(RULES, async (env) => {
      await seed(env);
      for (const name of Object.keys(COLLECTIONS)) {
        const ref = client(env, 'adminA').doc(`${name}/x`);
        assert.equal(await allowed(() => ref.get()), false, name);
        assert.equal(await allowed(() => ref.set({ a: 1 })), false, name);
      }
    }));
});
