// Marge sous les limites de Firestore pour l'opération la plus coûteuse :
// dernier paquet de 6 réimpressions, confirmé par un admin.
//
// Le paquet utilise environ 16 accès sur 20. On ajoute MARGIN accès inutiles
// aux règles : la confirmation doit encore passer. Mesuré le 24/12/2026 sur
// l'émulateur : refus à partir de 9 à 11 accès ajoutés, selon les passages.
const { describe, test } = require('node:test');
const assert = require('node:assert/strict');
const { readRules, initialize, scopeTo } = require('./layouts');
const { ST, key, newBatchId, batchDoc, confirmChunk } = require('./lot_client');

const RULES = readRules('firestore_orgs.rules');

/** Ajoute `count` accès distincts après `anchor` (une condition des règles). */
function withExtraReads(anchor, count) {
  assert.equal(RULES.split(anchor).length, 2, `repere unique attendu : ${anchor}`);
  const extra = Array.from(
    { length: count },
    (_, i) => ` && !exists(/databases/$(database)/documents/marge/m${i})`,
  ).join('');
  return RULES.replace(anchor, anchor + extra);
}

async function accepts(rules) {
  const env = await initialize(rules);
  try {
    await env.clearFirestore();
    const items = Array.from({ length: 6 }, (_, i) => ({
      value: `ETU-${i}`, decision: 'reprint', reason: 'Carte perdue', at: 1,
    }));
    const id = newBatchId();
    await env.withSecurityRulesDisabled(async (ctx) => {
      const org = scopeTo('org-a', ctx.firestore());
      await org.doc('users/chef').set({ role: 'admin', status: 'active', username: 'chef' });
      await org.doc('users/op').set({ role: 'user', status: 'active', username: 'op' });
      await org.doc(`batches/${id}`).set({ ...batchDoc('op', 'op', items), status: 'envoye_imprimerie' });
      for (const i of items) {
        await org.doc(`cards/${key(i.value)}`).set({
          idType: 'matricule', printCount: 1, firstPrintedAt: ST(), lastPrintedAt: ST(),
          lastPrintedByUid: 'op', lastPrintedByName: 'op', lastBatchId: 'ancien', hasOperator: true,
        });
      }
    });
    const chef = scopeTo('org-a', env.authenticatedContext('chef').firestore());
    try {
      return (await confirmChunk(chef, 'chef', id)) === true;
    } catch (e) {
      if (e.code !== 'permission-denied') throw e;
      return false;
    }
  } finally {
    await env.cleanup();
  }
}

const MARGIN = 4;

describe('limites Firestore : confirmation de 6 cartes', () => {
  for (const [name, anchor] of [
    ['lot', '&& added >= 1 && added <= 6'],
    ['carte', '&& d.hasOperator == true'],
    ['evenement', '&& request.resource.data.confirmedByUid == request.auth.uid'],
  ]) {
    test(`${name} : encore ${MARGIN} acces disponibles`, async () => {
      assert.equal(await accepts(withExtraReads(anchor, MARGIN)), true);
    });
  }

  test('la methode detecte bien un depassement', async () => {
    assert.equal(await accepts(withExtraReads('&& added >= 1 && added <= 6', 20)), false);
  });
});
