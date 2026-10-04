// Tests unitaires du cycle de vie des lots (données fictives).
const test = require('node:test');
const assert = require('node:assert/strict');

const { STATUS, TRANSITIONS, canTransition } = require('../batch_state');
const {
  BatchError,
  normalizeItems,
  checkAgainstHistory,
  assertTransitionAllowed,
  planConfirmation,
} = require('../batches');

const user = { role: 'user', status: 'active', username: 'amina_diallo' };
const admin = { role: 'admin', status: 'active', username: 'admin_un' };

const item = (value, decision = 'new', reason = '') => ({
  idType: 'matricule',
  value,
  decision,
  reason,
});

const assertBatchError = (fn, code) =>
  assert.throws(fn, (e) => e instanceof BatchError && e.code === code);

// ── Transitions ───────────────────────────────────────────────────────────

const VALID = [
  ['brouillon', 'controle'],
  ['brouillon', 'annule'],
  ['controle', 'brouillon'],
  ['controle', 'pdf_prepare'],
  ['controle', 'annule'],
  ['pdf_prepare', 'enregistre_local'],
  ['pdf_prepare', 'envoye_imprimerie'],
  ['pdf_prepare', 'annule'],
  ['enregistre_local', 'impression_confirmee'],
  ['enregistre_local', 'annule'],
  ['envoye_imprimerie', 'impression_confirmee'],
  ['envoye_imprimerie', 'annule'],
];

test('transitions valides : exactement le tableau valide', () => {
  const all = Object.values(STATUS);
  for (const from of all) {
    for (const to of all) {
      const expected = VALID.some(([f, t]) => f === from && t === to);
      assert.equal(canTransition(from, to), expected, `${from} -> ${to}`);
    }
  }
  assert.equal(Object.keys(TRANSITIONS).length, all.length);
});

test('transitions invalides typiques refusees', () => {
  for (const [from, to] of [
    ['brouillon', 'impression_confirmee'],
    ['controle', 'impression_confirmee'],
    ['pdf_prepare', 'impression_confirmee'],
    ['impression_confirmee', 'annule'],
    ['annule', 'brouillon'],
    ['enregistre_local', 'envoye_imprimerie'],
    ['inconnu', 'controle'],
  ]) {
    assert.equal(canTransition(from, to), false, `${from} -> ${to}`);
  }
});

test('droits de transition : proprietaire, admin, autres', () => {
  const batch = { ownerUid: 'u1', status: 'enregistre_local' };
  assert.doesNotThrow(() =>
    assertTransitionAllowed({ batch, actorUid: 'u1', actor: user, to: 'impression_confirmee' }),
  );
  // Un admin confirme ou annule le lot d'un autre...
  assert.doesNotThrow(() =>
    assertTransitionAllowed({ batch, actorUid: 'a1', actor: admin, to: 'annule' }),
  );
  // ... mais ne le fait pas avancer à sa place vers les autres états.
  assertBatchError(
    () =>
      assertTransitionAllowed({
        batch: { ownerUid: 'u1', status: 'controle' },
        actorUid: 'a1',
        actor: admin,
        to: 'pdf_prepare',
      }),
    'permission-denied',
  );
  // Un autre user, l'imprimerie, un compte bloqué : refus.
  for (const [uid, actor] of [
    ['u2', user],
    ['i1', { role: 'imprimerie', status: 'active' }],
    ['u1', { role: 'user', status: 'blocked' }],
    ['u1', { role: 'imprimerie', status: 'active' }],
  ]) {
    assertBatchError(
      () => assertTransitionAllowed({ batch, actorUid: uid, actor, to: 'impression_confirmee' }),
      'permission-denied',
    );
  }
});

test('transition invalide refusee meme pour le proprietaire', () => {
  assertBatchError(
    () =>
      assertTransitionAllowed({
        batch: { ownerUid: 'u1', status: 'controle' },
        actorUid: 'u1',
        actor: user,
        to: 'impression_confirmee',
      }),
    'failed-precondition',
  );
});

// ── Décisions ─────────────────────────────────────────────────────────────

test('reimpression sans motif refusee, motif normalise sinon', () => {
  assertBatchError(() => normalizeItems([item('ETU-0001', 'reprint', '   ')]), 'invalid-argument');
  const [checked] = normalizeItems([item(' etu-0001 ', 'reprint', ' Carte perdue ')]);
  assert.equal(checked.value, 'ETU-0001');
  assert.equal(checked.reason, 'Carte perdue');
  assert.equal(checked.key, 'matricule_ETU-0001');
});

test('approbation admin non activee : refusee', () => {
  assertBatchError(
    () => normalizeItems([item('ETU-0001', 'pending_approval')]),
    'failed-precondition',
  );
});

test('lot vide, identifiant invalide ou en double : refuses', () => {
  assertBatchError(() => normalizeItems([]), 'invalid-argument');
  assertBatchError(() => normalizeItems([item('AB')]), 'invalid-argument');
  assertBatchError(() => normalizeItems([item('ETU-1'), item('etu-1')]), 'invalid-argument');
  assertBatchError(() => normalizeItems([item('ETU-1', 'removed')]), 'invalid-argument');
});

test('carte inedite acceptee ; deja imprimee sans decision refusee', () => {
  const items = normalizeItems([item('ETU-0001'), item('ETU-0002')]);
  const checked = checkAgainstHistory(items, {});
  assert.deepEqual(checked.map((i) => i.printCountAtCheck), [0, 0]);

  assert.throws(
    () => checkAgainstHistory(items, { 'matricule_ETU-0002': 1 }),
    (e) => e.code === 'failed-precondition' && e.details.conflicts[0] === 'ETU-0002',
  );
});

test('carte deja imprimee : retiree ou reimprimee avec motif acceptee', () => {
  const counts = { 'matricule_ETU-0002': 2 };
  const removed = checkAgainstHistory(
    normalizeItems([item('ETU-0001'), item('ETU-0002', 'removed')]),
    counts,
  );
  assert.equal(removed[1].decision, 'removed');

  const reprint = checkAgainstHistory(
    normalizeItems([item('ETU-0002', 'reprint', 'Carte abimee')]),
    counts,
  );
  assert.equal(reprint[0].printCountAtCheck, 2);
});

// ── Confirmation ──────────────────────────────────────────────────────────

test('confirmation : index d\'impression et nature (impression/reimpression)', () => {
  const batch = {
    items: [
      { key: 'k1', value: 'ETU-1', decision: 'new', printCountAtCheck: 0 },
      { key: 'k2', value: 'ETU-2', decision: 'reprint', printCountAtCheck: 2, reason: 'Perdue' },
      { key: 'k3', value: 'ETU-3', decision: 'removed', printCountAtCheck: 1 },
    ],
  };
  const plan = planConfirmation(batch, { k1: 0, k2: 2, k3: 1 });
  assert.deepEqual(plan.conflicts, []);
  assert.deepEqual(
    plan.prints.map((p) => [p.key, p.printIndex, p.kind]),
    [
      ['k1', 1, 'print'],
      ['k2', 3, 'reprint'],
    ],
  );
});

test('confirmation refusee si une carte a ete imprimee entre-temps', () => {
  const batch = {
    items: [{ key: 'k1', value: 'ETU-1', decision: 'new', printCountAtCheck: 0 }],
  };
  assert.deepEqual(planConfirmation(batch, { k1: 1 }).conflicts, ['ETU-1']);
});
