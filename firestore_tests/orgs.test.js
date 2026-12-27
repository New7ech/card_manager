// Organisations, invitations et arrivée d'un membre (firestore.rules).
const { describe, test, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const { assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app');
const { orgs } = require('./layouts');
const { ST, offer } = require('./lot_client');

const { Timestamp } = firebase.firestore;
const inDays = (n) => Timestamp.fromMillis(Date.now() + n * 24 * 3600 * 1000);
const CODE = 'ABCDEFGH2345';

let env;
const db = (uid) => env.authenticatedContext(uid).firestore();

const invitation = (by, extra = {}) => ({
  role: 'user', createdByUid: by, createdAt: ST(), expiresAt: inDays(6), usedByUid: null, usedAt: null,
  ...extra,
});

/** Arrivée d'un membre, comme l'application le fera au lot 1C. */
function join(uid, { orgId = 'org-a', code = CODE, username = 'nouveau', member = {}, skip = [], account = {} } = {}) {
  const store = db(uid);
  const org = `orgs/${orgId}`;
  const batch = store.batch();
  if (!skip.includes('member')) {
    batch.set(store.doc(`${org}/members/${uid}`), {
      uid, username, role: 'user', status: 'active', provider: 'password', inviteCode: code,
      createdAt: ST(), lastLoginAt: ST(), updatedAt: ST(), ...member,
    });
  }
  if (!skip.includes('username')) batch.set(store.doc(`${org}/usernames/${username}`), { uid });
  if (!skip.includes('invitation')) {
    batch.update(store.doc(`${org}/invitations/${code}`), { usedByUid: uid, usedAt: ST() });
  }
  if (!skip.includes('user')) {
    batch.set(store.doc(`users/${uid}`), { orgId, createdAt: ST(), lastLoginAt: ST(), ...account });
  }
  return batch.commit();
}

before(async () => {
  env = await orgs.initialize();
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const store = ctx.firestore();
    await store.doc('platform_admins/plateforme').set({});
    for (const orgId of ['org-a', 'org-b']) {
      await store.doc(`orgs/${orgId}`).set({ name: orgId, createdAt: Timestamp.now(), updatedAt: Timestamp.now(), ...offer() });
    }
    for (const [uid, role] of [['adminA', 'admin'], ['opA', 'user']]) {
      await store.doc(`users/${uid}`).set({ orgId: 'org-a', createdAt: Timestamp.now() });
      await store.doc(`orgs/org-a/members/${uid}`).set({ uid, username: uid.toLowerCase(), role, status: 'active' });
      await store.doc(`orgs/org-a/usernames/${uid.toLowerCase()}`).set({ uid });
    }
    await store.doc(`orgs/org-a/invitations/${CODE}`).set(invitation('adminA'));
    await store.doc('orgs/org-a/invitations/EXPIREE22222').set(invitation('adminA', { expiresAt: inDays(-1) }));
  });
});

describe('organisations', () => {
  const org = (extra = {}) => ({
    name: 'Imprimerie fictive', createdAt: ST(), updatedAt: ST(), ...offer(), offerEventId: 'e1', ...extra,
  });
  const event = (by, extra = {}) => ({ ...offer(), byUid: by, createdAt: ST(), ...extra });
  /** Organisation et trace de son offre, dans la même écriture. */
  const create = (uid, id, extra = {}) => {
    const store = db(uid);
    const batch = store.batch();
    const data = org(extra);
    batch.set(store.doc(`orgs/${id}`), data);
    batch.set(store.doc(`orgs/${id}/offer_events/e1`), event(uid, { offerEndsAt: data.offerEndsAt }));
    return batch.commit();
  };

  test('le super-admin cree l\'organisation et invite son premier admin', async () => {
    const store = db('plateforme');
    const batch = store.batch();
    const data = org();
    batch.set(store.doc('orgs/org-c'), data);
    batch.set(store.doc('orgs/org-c/offer_events/e1'), event('plateforme', { offerEndsAt: data.offerEndsAt }));
    batch.set(store.doc(`orgs/org-c/invitations/${CODE}`), invitation('plateforme', { role: 'admin' }));
    await assertSucceeds(batch.commit());
    await assertSucceeds(join('chefC', { orgId: 'org-c', member: { role: 'admin' } }));
    await assertSucceeds(db('chefC').collection('orgs/org-c/members').limit(500).get());
  });

  test('le super-admin n\'invite ni operateur, ni dans une organisation inexistante', async () => {
    const store = db('plateforme');
    await assertFails(store.doc('orgs/org-a/invitations/ZZZZZZZZ2222').set(invitation('plateforme')));
    await assertFails(
      store.doc(`orgs/fantome/invitations/${CODE}`).set(invitation('plateforme', { role: 'admin' })));
  });

  test('personne d\'autre ne cree, ne modifie ni ne liste les organisations', async () => {
    for (const uid of ['adminA', 'opA', 'libre']) {
      await assertFails(create(uid, 'org-c'));
      await assertFails(db(uid).doc('orgs/org-a').update({ name: 'X', updatedAt: ST() }));
      await assertFails(db(uid).collection('orgs').limit(500).get());
    }
    await assertSucceeds(db('plateforme').collection('orgs').limit(500).get());
  });

  test('identifiant ou contenu invalide refuse', async () => {
    const store = db('plateforme');
    for (const id of ['Org-C', 'a', '-abc', 'abc-', 'a b c']) await assertFails(create('plateforme', id));
    await assertFails(create('plateforme', 'org-c', { name: '' }));
    await assertFails(create('plateforme', 'org-c', { autre: 1 }));
    await assertFails(store.doc('orgs/org-c').set(org())); // Sans trace.
    await assertSucceeds(create('plateforme', 'org-c'));
  });

  test('personne ne se nomme super-admin', async () => {
    for (const uid of ['adminA', 'plateforme']) {
      await assertFails(db(uid).doc('platform_admins/adminA').set({}));
      await assertFails(db(uid).doc('platform_admins/plateforme').delete());
    }
  });
});

describe('invitations', () => {
  test('un admin invite pour chaque role ; un operateur non', async () => {
    let n = 2;
    for (const role of ['admin', 'user', 'imprimerie']) {
      await assertSucceeds(
        db('adminA').doc(`orgs/org-a/invitations/ZZZZZZZZ222${n++}`).set(invitation('adminA', { role })));
    }
    await assertFails(db('opA').doc('orgs/org-a/invitations/ZZZZZZZZ3333').set(invitation('opA')));
  });

  test('invitation mal formee refusee', async () => {
    const create = (data, code = 'ZZZZZZZZ2222') => db('adminA').doc(`orgs/org-a/invitations/${code}`).set(data);
    await assertFails(create(invitation('adminA'), 'COURT'));
    await assertFails(create(invitation('adminA'), 'abcdefgh2345'));
    await assertFails(create(invitation('opA')));
    await assertFails(create(invitation('adminA', { role: 'superadmin' })));
    await assertFails(create(invitation('adminA', { expiresAt: inDays(8) })));
    await assertFails(create(invitation('adminA', { expiresAt: inDays(-1) })));
    await assertFails(create(invitation('adminA', { usedByUid: 'opA' })));
  });

  test('code non utilise : annulable ; code utilise : trace conservee', async () => {
    const ref = db('adminA').doc(`orgs/org-a/invitations/${CODE}`);
    await assertSucceeds(join('nouveau'));
    await assertFails(ref.delete());
    await assertSucceeds(db('adminA').doc('orgs/org-a/invitations/EXPIREE22222').delete());
  });
});

describe('arrivee d\'un membre', () => {
  test('avec un code valide : membre actif, avec le role de l\'invitation', async () => {
    await assertSucceeds(join('nouveau'));
    const me = await db('nouveau').doc('orgs/org-a/members/nouveau').get();
    assert.equal(me.data().role, 'user');
    await assertFails(db('nouveau').collection('orgs/org-a/members').limit(500).get());
  });

  test('code inconnu, expire, deja utilise ou d\'une autre organisation : refuse', async () => {
    await assertFails(join('nouveau', { code: 'ZZZZZZZZ9999' }));
    await assertFails(join('nouveau', { code: 'EXPIREE22222' }));
    await assertFails(join('nouveau', { orgId: 'org-b' }));
    await assertSucceeds(join('nouveau'));
    await assertFails(join('second', { username: 'second' }));
  });

  test('impossible de choisir son role, son statut ou un champ en plus', async () => {
    for (const member of [{ role: 'admin' }, { status: 'blocked' }, { stats: { ocr: 9 } }, { uid: 'opA' }]) {
      await assertFails(join('nouveau', { member }));
    }
  });

  test('transaction incomplete refusee', async () => {
    for (const part of ['member', 'username', 'invitation', 'user']) {
      await assertFails(join('nouveau', { skip: [part] }));
    }
  });

  test('nom deja pris ou invalide refuse', async () => {
    await assertFails(join('nouveau', { username: 'opa' }));
    for (const username of ['ab', 'Avec Espace', 'MAJUSCULES', 'x'.repeat(31)]) {
      await assertFails(join('nouveau', { username }));
    }
  });

  test('un compte n\'a qu\'une organisation, sans pouvoir en changer', async () => {
    await env.withSecurityRulesDisabled((ctx) =>
      ctx.firestore().doc(`orgs/org-b/invitations/${CODE}`).set(invitation('x')));
    await assertFails(join('opA', { orgId: 'org-b' }));
    await assertFails(join('opA', { orgId: 'org-b', skip: ['user'] }));
    await assertFails(db('opA').doc('users/opA').update({ orgId: 'org-b' }));
    await assertFails(db('opA').doc('users/opA').delete());
    await assertSucceeds(db('opA').doc('users/opA').update({ lastLoginAt: ST() }));
  });

  test('un membre bloque ne revient pas avec un nouveau code', async () => {
    await env.withSecurityRulesDisabled((ctx) =>
      ctx.firestore().doc('orgs/org-a/members/opA').update({ status: 'blocked' }));
    await assertFails(join('opA'));
  });
});
