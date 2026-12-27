// Répétition complète : ancien projet → nouveau → retour arrière → nouvelle
// migration, avec les vraies règles des deux projets et des données fictives.
const { describe, test, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { initializeTestEnvironment, assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const { readRules, scopeTo } = require('./layouts');
const { ST, key, newBatchId, batchDoc, newCards, confirmChunk, recordExport, offer, adminAction } = require('./lot_client');

const ANCIEN = `demo-ancien-${process.pid}`;
const NOUVEAU = `demo-nouveau-${process.pid}`;
const SHA = 'a'.repeat(64);
const DOSSIER = fs.mkdtempSync(path.join(os.tmpdir(), 'migration-'));
const PASSE = 'mot-de-passe-fictif';
const options = { organisation: 'historique', nom: 'Organisation historique', noms: { op: 'awa.diallo' } };
const faire = { ...options, executer: true };

let ancienEnv; let nouveauEnv; let m; let ancien; let nouveau;
const environnement = (projectId, rules) =>
  initializeTestEnvironment({ projectId, firestore: { rules, host: '127.0.0.1', port: 8080 } });
const vieux = (uid) => ancienEnv.authenticatedContext(uid).firestore();
const neuf = (uid) => scopeTo('historique', nouveauEnv.authenticatedContext(uid).firestore());
const adminAncien = (fn) => ancienEnv.withSecurityRulesDisabled((c) => fn(c.firestore()));
const adminNouveau = (fn) => nouveauEnv.withSecurityRulesDisabled((c) => fn(scopeTo('historique', c.firestore())));
const compteur = async (base, collection, valeur) =>
  Number((await base.lister(collection)).get(key(valeur))?.fields.printCount.integerValue ?? 0);

before(async () => {
  ancienEnv = await environnement(ANCIEN, readRules('outils/migration/ancien.rules'));
  nouveauEnv = await environnement(NOUVEAU, readRules('firestore.rules'));
  m = {
    ...await import('../outils/migration/base.mjs'), ...await import('../outils/migration/modele.mjs'),
    ...await import('../outils/migration/operations.mjs'), ...await import('../outils/migration/sauvegarde.mjs'),
  };
  ancien = new m.Base(ANCIEN);
  nouveau = new m.Base(NOUVEAU);
});
after(async () => {
  await ancienEnv.cleanup();
  await nouveauEnv.cleanup();
  fs.rmSync(DOSSIER, { recursive: true });
});

/** Lot de l'ancienne app, du contrôle à la confirmation, sous ses règles. */
async function ancienLot(valeurs, motifs = {}, { arret } = {}) {
  const db = vieux('op');
  const id = newBatchId();
  const reasons = Object.fromEntries(Object.entries(motifs).map(([v, r]) => [key(v), r]));
  const ref = db.doc(`batches/${id}`);
  await ref.set({
    ownerUid: 'op', ownerName: 'Awa Diallo', status: 'controle',
    items: valeurs.map((v) => ({
      key: key(v), idType: 'matricule', value: v, decision: motifs[v] ? 'reprint' : 'new', reason: motifs[v] ?? '', printCountAtCheck: 0,
    })),
    itemKeys: valeurs.map(key), reasons, cardCount: valeurs.length, reprintCount: Object.keys(reasons).length,
    removedCount: 0, confirmedKeys: [], confirmedCount: 0, createdAt: ST(), updatedAt: ST(),
  });
  if (arret) return id;
  await ref.update({ status: 'pdf_prepare', pdfSha256: SHA, updatedAt: ST() });
  await ref.update({ status: 'enregistre_local', updatedAt: ST() });
  await db.runTransaction(async (tx) => {
    const cartes = await Promise.all(valeurs.map((v) => tx.get(db.doc(`cards/${key(v)}`))));
    cartes.forEach((c, i) => {
      const n = c.data()?.printCount ?? 0;
      const qui = { lastPrintedByUid: 'op', lastPrintedByName: 'Awa Diallo', lastBatchId: id, hasOperator: true };
      tx.set(c.ref, {
        idType: 'matricule', printCount: n + 1, firstPrintedAt: c.data()?.firstPrintedAt ?? ST(), lastPrintedAt: ST(), ...qui,
      });
      tx.set(db.doc(`print_events/${id}_${c.ref.id}`), {
        batchId: id, cardKey: c.ref.id, idType: 'matricule', value: valeurs[i], kind: n ? 'reprint' : 'print',
        reason: n ? motifs[valeurs[i]] ?? '' : '', printIndex: n + 1, operatorUid: 'op', operatorName: 'Awa Diallo',
        confirmedByUid: 'op', createdAt: ST(),
      });
    });
    tx.set(db.doc(`reports/${id}_audit`), {
      batchId: id, kind: 'audit', ownerUid: 'op', ownerName: 'Awa Diallo', createdByUid: 'op', createdAt: ST(), seenBy: [],
    });
    tx.update(ref, {
      status: 'impression_confirmee', confirmedKeys: valeurs.map(key), confirmedCount: valeurs.length,
      confirmedAt: ST(), confirmedByUid: 'op', updatedAt: ST(),
    });
  });
  return id;
}

/** Même parcours dans la nouvelle app, sous les nouvelles règles. */
async function nouveauLot(items) {
  const db = neuf('op');
  const id = newBatchId();
  await db.doc(`batches/${id}`).set(batchDoc('op', 'awa.diallo', items));
  await db.doc(`batches/${id}`).update({ status: 'pdf_prepare', pdfSha256: SHA, updatedAt: ST() });
  await recordExport(db, 'op', id);
  await db.doc(`batches/${id}`).update({ status: 'enregistre_local', updatedAt: ST() });
  await confirmChunk(db, 'op', id);
  return id;
}

const ouvrir = () => adminNouveau((org) => org.org.update(offer()));

beforeEach(async () => {
  await ancienEnv.clearFirestore();
  await nouveauEnv.clearFirestore();
  await adminAncien(async (db) => {
    const fiche = (uid, username, role, extra = {}) => db.doc(`users/${uid}`).set({
      uid, username, role, status: 'active', email: `${username}@cardmanager.internal`, provider: 'password',
      createdAt: ST(), updatedAt: ST(), ...extra,
    });
    await fiche('chef', 'Chef', 'admin');
    await fiche('chef2', 'chef2', 'admin');
    await fiche('op', 'Awa Diallo', 'user', { email: 'awa@exemple.test', provider: 'google.com' });
    await fiche('parti', 'parti', 'user', { status: 'deleted', email: 'parti@exemple.test' });
    await db.collection('duplication_events').add({ operatorUid: 'chef', operatorName: 'Chef', copies: 3, createdAt: ST() });
    await db.collection('activity_feed').add({
      userId: 'chef', username: 'Chef', action: 'Blocage', details: 'Test', count: null, timestamp: ST(),
    });
  });
  await ancienLot(['M1', 'M2', 'M3']);
  await ancienLot(['M1'], { M1: 'Carte perdue' });
});

describe('migration', () => {
  test('simulation par défaut : rien n\'est écrit', async () => {
    const plan = await m.migrer(ancien, nouveau, options);
    assert.ok(plan.ecritures.length > 10);
    assert.deepEqual(await m.toutLire(nouveau), {});
  });

  test('copie complète, contrôlée, puis relancée sans doublon', async () => {
    const avant = await m.toutLire(ancien);
    await m.migrer(ancien, nouveau, faire);
    const { compte, impressions } = await m.verifier(ancien, nouveau, options);
    for (const c of Object.values(compte)) assert.equal(c.ancien, c.nouveau);
    assert.deepEqual(impressions, { ancien: 4, nouveau: 4 });
    assert.deepEqual(await m.toutLire(ancien), avant, 'l\'ancien projet est intact');

    const copie = await m.toutLire(nouveau);
    const sansSuivi = ({ [`migrations/historique`]: _, ...reste }) => reste;
    assert.equal((await m.migrer(ancien, nouveau, faire)).ecritures.length, 0);
    assert.deepEqual(sansSuivi(await m.toutLire(nouveau)), sansSuivi(copie));

    const membre = copie['orgs/historique/members/op'];
    assert.equal(membre.username.stringValue, 'awa.diallo');
    assert.equal(membre.email.stringValue, 'awa@exemple.test');
    assert.equal(copie['orgs/historique/members/chef'].email, undefined, 'adresse technique non reprise');
    assert.equal(copie['orgs/historique/members/parti'].email, undefined, 'compte supprimé : email effacé');
    assert.ok(copie['orgs/historique/members/parti'].expireAt);
  });

  test('une coupure se reprend avec la même commande', async () => {
    const coupee = new m.Base(NOUVEAU);
    const ecrire = coupee.ecrire.bind(coupee);
    let appels = 0;
    coupee.ecrire = async (e) => {
      if (++appels === 2) {
        await ecrire(e.slice(0, 7));
        throw new m.Arret('coupure');
      }
      return ecrire(e);
    };
    await assert.rejects(m.migrer(ancien, coupee, faire), /coupure/);
    await assert.rejects(m.retour(ancien, nouveau, faire), /pas terminée/);
    await m.migrer(ancien, nouveau, faire);
    await m.verifier(ancien, nouveau, options);
  });

  test('données inattendues : liste et arrêt, sans correction', async () => {
    const lot = await ancienLot(['M9'], {}, { arret: true });
    await adminAncien(async (db) => {
      await db.doc('users/double').set({ uid: 'double', username: 'CHEF', status: 'active' });
      await db.doc('cards/matricule_X').set({ printCount: 'deux', lastPrintedAt: ST(), couleur: 'bleu' });
    });
    await assert.rejects(m.migrer(ancien, nouveau, faire), (e) =>
      /printCount.*type inattendu/.test(e.message) && /champ inconnu « couleur »/.test(e.message));
    await adminAncien((db) => db.doc('cards/matricule_X').delete());
    await assert.rejects(m.migrer(ancien, nouveau, { ...faire, noms: {} }), (e) =>
      e.message.includes(`${lot} : lot en cours`) && /« chef » déjà pris/.test(e.message)
      && /« awa diallo » refusé/.test(e.message));
    await adminAncien((db) => db.doc('settings/telegram').set({ a: 1 }));
    await assert.rejects(m.migrer(ancien, nouveau, faire), /Collections inconnues[\s\S]*settings/);
    assert.deepEqual(await m.toutLire(nouveau), {});
  });

  test('organisation déjà créée dans l\'app : refus', async () => {
    await adminNouveau((org) => org.org.set({ name: 'Autre' }));
    await assert.rejects(m.migrer(ancien, nouveau, faire), /ne vient pas d'une migration/);
  });

  test('les nouvelles règles protègent les cartes migrées', async () => {
    await m.migrer(ancien, nouveau, faire);
    await assertFails(nouveauLot(newCards('M7'))); // Fermée tant qu'aucune offre n'est réglée.
    await ouvrir();
    await assertFails(nouveauLot(newCards('M2'))); // Déjà imprimée : motif exigé.
    await nouveauLot([{ value: 'M2', decision: 'reprint', reason: 'Carte abimee', at: 1 }]);
    assert.equal(await compteur(nouveau, 'orgs/historique/cards', 'M2'), 2);
    await assertSucceeds(neuf('chef').collection('users').limit(10).get());
  });
});

describe('retour arrière', () => {
  beforeEach(async () => {
    await m.migrer(ancien, nouveau, faire);
    await ouvrir();
  });

  test('impressions rejouées, anti-doublon conservé, puis nouvelle migration', async () => {
    const lot = await nouveauLot([
      { value: 'M2', decision: 'reprint', reason: 'Carte abimee', at: 1 }, { value: 'N1', decision: 'new' }]);
    await adminAction(neuf('chef'), 'chef', 'chef', 'users/op', 'Modif Role', 'op', { role: 'imprimerie' });

    await assert.rejects(m.migrer(ancien, nouveau, faire), /lancez d'abord « retour »/);
    const avant = await m.toutLire(ancien);
    assert.ok((await m.retour(ancien, nouveau, options)).ecritures.length > 0);
    assert.deepEqual(await m.toutLire(ancien), avant, 'simulation');

    await m.retour(ancien, nouveau, faire);
    assert.equal((await m.retour(ancien, nouveau, faire)).ecritures.length, 0, 'relancé sans doublon');
    assert.equal(await compteur(ancien, 'cards', 'M2'), 2);
    assert.equal(await compteur(ancien, 'cards', 'N1'), 1);
    assert.ok((await ancien.lister('print_events')).has(`${lot}_${key('N1')}`));
    const op = (await ancien.lister('users')).get('op').fields;
    assert.equal(op.role.stringValue, 'imprimerie');
    assert.equal(op.username.stringValue, 'Awa Diallo', 'ancien nom conservé');

    // L'ancienne app connaît les cartes imprimées depuis la bascule.
    await adminAncien((db) => db.doc('users/op').update({ role: 'user' }));
    await assertFails(ancienLot(['N1']));
    await ancienLot(['N1', 'M8'], { N1: 'Carte volee' });
    await adminAncien((db) => db.doc('users/op').update({ updatedAt: ST() }));
    const abandon = [...(await ancien.lister('batches'))].find(([, d]) => d.fields.status.stringValue === 'enregistre_local')[0];
    await vieux('op').doc(`batches/${abandon}`).update({ status: 'annule', updatedAt: ST() });

    await m.migrer(ancien, nouveau, faire);
    const { impressions } = await m.verifier(ancien, nouveau, options);
    assert.deepEqual(impressions, { ancien: 8, nouveau: 8 });
    assert.equal(await compteur(nouveau, 'orgs/historique/cards', 'N1'), 2);
    await assertFails(nouveauLot(newCards('M8')));
    assert.equal((await m.migrer(ancien, nouveau, faire)).ecritures.length, 0);
  });

  test('ancien projet utilisé après la bascule : arrêt', async () => {
    await ancienLot(['M5']);
    await assert.rejects(m.retour(ancien, nouveau, faire), /imprimé après la bascule/);
  });

  test('un effacement demandé par une personne est rejoué', async () => {
    const id = key('M3');
    const { lastBatchId } = await (async () => {
      let d;
      await adminNouveau(async (org) => { d = (await org.doc(`cards/${id}`).get()).data(); });
      return d;
    })();
    await adminNouveau(async (org) => {
      await org.doc(`cards/${id}`).delete();
      await org.doc(`activity_feed/effacement_${lastBatchId}_${m.empreinte(id)}`).set({
        userId: 'chef', username: 'chef', action: 'Effacement Carte', details: 'Demande', count: null, timestamp: ST(),
        refId: m.empreinte(id),
      });
    });
    await assert.rejects(m.migrer(ancien, nouveau, faire), /plus récents/); // Ne ressuscite pas la carte.
    await m.retour(ancien, nouveau, faire);
    assert.equal((await ancien.lister('cards')).has(id), false);
  });

  test('ancien projet en lecture seule pendant la bascule', async () => {
    const fige = await environnement(ANCIEN, readRules('outils/migration/lecture_seule.rules'));
    try {
      await assertFails(ancienLot(['M6']));
      await assertFails(fige.authenticatedContext('chef').firestore().doc('users/chef').update({ updatedAt: ST() }));
      await assertSucceeds(fige.authenticatedContext('chef').firestore().collection('cards').get());
      await assertFails(fige.authenticatedContext('op').firestore().collection('cards').get());
    } finally {
      await fige.cleanup();
      await (await environnement(ANCIEN, readRules('outils/migration/ancien.rules'))).cleanup();
    }
  });
});

describe('sauvegarde et restauration', () => {
  test('restaurée à l\'identique dans une base distincte', async () => {
    await m.migrer(ancien, nouveau, faire);
    await ouvrir();
    await nouveauLot(newCards('N1'));
    await nouveau.ecrire([nouveau.creer('orgs/historique/reports/types', {
      a: { nullValue: null }, b: { doubleValue: 1.5 }, c: { bytesValue: 'AQI=' }, d: { geoPointValue: { latitude: 12.3, longitude: -1.5 } },
      e: { timestampValue: '2026-01-01T00:00:00.123456Z' }, f: { arrayValue: { values: [{ mapValue: { fields: { g: { integerValue: '9007199254740993' } } } }] } },
    })]);
    const fichier = path.join(DOSSIER, 'a.cms');
    const nombre = await m.sauvegarder(nouveau, fichier, PASSE);
    const original = await m.toutLire(nouveau);
    assert.equal(nombre, Object.keys(original).length);
    assert.equal(fs.readFileSync(fichier).includes('matricule'), false, 'fichier chiffré');
    await assert.rejects(m.sauvegarder(nouveau, fichier, PASSE), { code: 'EEXIST' });

    const secours = new m.Base(`demo-secours-${process.pid}`);
    assert.equal((await m.restaurer(secours, fichier, PASSE)).aEcrire, nombre);
    assert.deepEqual(await m.toutLire(secours), {}, 'simulation');
    // Coupure au milieu, puis reprise.
    const docs = Object.entries(m.lireSauvegarde(fichier, PASSE).docs);
    await secours.ecrire(docs.slice(0, 5).map(([c, f]) => secours.creer(c, f)));
    assert.equal((await m.restaurer(secours, fichier, PASSE, { executer: true })).aEcrire, nombre - 5);
    assert.deepEqual(await m.toutLire(secours), original);

    await assert.rejects(m.restaurer(ancien, fichier, PASSE, { executer: true }), /déjà d'autres données/);
    assert.throws(() => m.lireSauvegarde(fichier, 'mauvais-mot-de-passe'), /incorrect/);
    const abime = fs.readFileSync(fichier);
    abime[abime.length - 5] ^= 1;
    fs.writeFileSync(path.join(DOSSIER, 'b.cms'), abime);
    assert.throws(() => m.lireSauvegarde(path.join(DOSSIER, 'b.cms'), PASSE), /abîmé/);
  });
});

describe('garde-fous', () => {
  test('projets réels refusés sans --reel, production jamais ciblée', async () => {
    assert.throws(() => new m.Base('gestioncarte-8c596'), /--reel/);
    process.env.JETON_GOOGLE = 'fictif';
    const production = new m.Base('gestioncarte-8c596', { reel: true, lectureSeule: true });
    delete process.env.JETON_GOOGLE;
    // Refus avant tout appel réseau.
    production.lister = production.collections = () => assert.fail('aucun accès attendu');
    await assert.rejects(m.migrer(ancien, production, faire), /ne peut pas être une cible/);
    await assert.rejects(m.restaurer(production, 'absent', PASSE), /ne peut pas être une cible/);
    await assert.rejects(production.ecrire([]), /lecture seule/);
  });

  test('comptes : même uid et mot de passe, nouvelle adresse technique', async () => {
    const users = await ancien.lister('users');
    const compte = (localId, email) => ({ localId, email, passwordHash: 'h', salt: 's', providerUserInfo: [{ providerId: 'password' }] });
    const r = m.convertirComptes({
      users: [compte('chef', 'chef@cardmanager.internal'), compte('op', 'awa@exemple.test'),
        compte('parti', 'parti@exemple.test'), compte('inconnu', 'x@exemple.test')],
    }, users, options);
    assert.deepEqual(r.fichier.users.map((u) => [u.localId, u.email, u.passwordHash]), [
      ['chef', 'chef@historique.cardmanager.internal', 'h'], ['op', 'awa@exemple.test', 'h']]);
    assert.equal(r.ecartes.length, 2);
    assert.deepEqual(r.sansCompte, ['chef2']);
  });
});
