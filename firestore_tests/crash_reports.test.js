// Rapports de plantage : écrits par un compte connecté, lus par le super-admin.
const { test, before, after, beforeEach } = require('node:test');
const { assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const { orgs } = require('./layouts');
const { ST, inDays } = require('./lot_client');

let env;
const db = (uid) => (uid ? env.authenticatedContext(uid) : env.unauthenticatedContext()).firestore();
const jour = () => Math.floor(Date.now() / 864e5);
const rapport = (extra = {}) => ({
  type: 'StateError', code: '', stack: 'package:card_manager/main.dart:1:1', version: '1.0.0+1',
  environment: 'emulateur', platform: 'android', slot: 3, createdAt: ST(), expireAt: inDays(90), ...extra,
});
const ecrire = (uid, id, extra) => db(uid).doc(`crash_reports/${id}`).set(rapport(extra));

before(async () => { env = await orgs.initialize(); });
after(async () => { await env.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled((c) => c.firestore().doc('platform_admins/plateforme').set({}));
});

test('un compte connecté signale, sans pouvoir modifier ni effacer', async () => {
  const id = `op_${jour()}_3`;
  await assertSucceeds(ecrire('op', id));
  await assertFails(ecrire('op', id)); // Même erreur, même jour.
  await assertFails(db('op').doc(`crash_reports/${id}`).delete());
  await assertFails(ecrire(null, `op_${jour()}_4`, { slot: 4 }));
});

test('nombre, taille et champs limités', async () => {
  await assertFails(ecrire('op', `autre_${jour()}_3`));
  await assertFails(ecrire('op', `op_${jour() + 1}_3`));
  await assertFails(ecrire('op', `op_${jour()}_10`, { slot: 10 }));
  const refuse = (extra) => assertFails(ecrire('op', `op_${jour()}_3`, extra));
  await refuse({ message: 'Carte N001' });
  await refuse({ stack: 'x'.repeat(2001) });
  await refuse({ type: 'x'.repeat(101) });
  await refuse({ code: 'Carte N001' });
  await refuse({ expireAt: inDays(400) });
});

test('lecture réservée au super-admin, liste limitée', async () => {
  const id = `op_${jour()}_3`;
  await ecrire('op', id);
  await assertFails(db('op').doc(`crash_reports/${id}`).get());
  await assertFails(db('op').collection('crash_reports').limit(10).get());
  await assertSucceeds(db('plateforme').collection('crash_reports').limit(20).get());
  await assertFails(db('plateforme').collection('crash_reports').get());
});
