// Tests des règles Firestore sur l'émulateur, avec des comptes fictifs.
// Lancement depuis la racine du dépôt :
//   firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix firestore_tests test"
const { describe, test, before, after, beforeEach } = require('node:test');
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

const PROFILES = {
  admin1: { role: 'admin', status: 'active', username: 'admin_un' },
  admin2: { role: 'admin', status: 'active', username: 'admin_deux' },
  adminBloque: { role: 'admin', status: 'blocked', username: 'admin_bloque' },
  user1: { role: 'user', status: 'active', username: 'amina_diallo' },
  user2: { role: 'user', status: 'active', username: 'jean_martin' },
  imp1: { role: 'imprimerie', status: 'active', username: 'fatou_ndiaye' },
  sansRole: { status: 'active', username: 'sara_benali' },
  roleInconnu: { role: 'superadmin', status: 'active', username: 'inconnu' },
};

let env;

const db = (uid) =>
  uid ? env.authenticatedContext(uid).firestore() : env.unauthenticatedContext().firestore();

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
    const fs = ctx.firestore();
    for (const [uid, profile] of Object.entries(PROFILES)) {
      await fs.doc(`users/${uid}`).set({
        uid,
        ...profile,
        provider: 'password',
        stats: { classement: 5, duplication: 5, ocr: 5 },
      });
    }
    await fs.doc('cards/matricule_ETU-0001').set({
      printCount: 1,
      lastPrintedAt: Timestamp.now(),
      lastPrintedByName: 'amina_diallo',
    });
    await fs.doc('batches/lot_u1').set({ ownerUid: 'user1', status: 'controle', items: [] });
    await fs.doc('print_events/evt_u1').set({ operatorUid: 'user1', batchId: 'lot_u1', kind: 'print' });
    await fs.doc('duplication_events/dup_imp').set({ operatorUid: 'imp1', copies: 3 });
    await fs.doc('report_recipients/direction').set({
      label: 'Direction', chatId: '-1001', kinds: ['audit'], active: true,
    });
    await fs.doc('report_dispatches/lot_u1_final').set({
      ownerUid: 'user1', status: 'failed', kind: 'final',
    });
    await fs.doc('activity_feed/existant').set({
      userId: 'user1',
      username: 'amina_diallo',
      action: 'Classement',
      details: 'Entree existante',
      count: 3,
      timestamp: Timestamp.now(),
    });
  });
});

describe('users : lecture', () => {
  test('chacun lit son propre profil, meme bloque', async () => {
    await assertSucceeds(db('user1').doc('users/user1').get());
    await assertSucceeds(db('adminBloque').doc('users/adminBloque').get());
  });

  test('un non-admin ne lit pas le profil des autres', async () => {
    for (const uid of ['user1', 'imp1', 'sansRole', 'roleInconnu']) {
      await assertFails(db(uid).doc('users/admin1').get());
      await assertFails(db(uid).collection('users').get());
    }
  });

  test('un admin actif liste les utilisateurs, pas un admin bloque', async () => {
    await assertSucceeds(db('admin1').collection('users').get());
    await assertFails(db('adminBloque').collection('users').get());
  });

  test('un visiteur non connecte ne lit rien', async () => {
    await assertFails(db(null).doc('users/user1').get());
  });
});

describe('users : creation du profil', () => {
  const profile = (uid, extra = {}) => ({
    uid,
    username: 'nouveau',
    status: 'active',
    provider: 'password',
    createdAt: FieldValue.serverTimestamp(),
    lastLoginAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
    ...extra,
  });

  test('inscription : profil actif sans role accepte', async () => {
    await assertSucceeds(db('nouveau').doc('users/nouveau').set(profile('nouveau')));
  });

  test('inscription : impossible de s\'attribuer un role', async () => {
    for (const role of ['user', 'admin', 'imprimerie']) {
      await assertFails(db('nouveau').doc('users/nouveau').set(profile('nouveau', { role })));
    }
  });

  test('inscription : impossible de se creer des compteurs ou un statut', async () => {
    await assertFails(
      db('nouveau').doc('users/nouveau').set(profile('nouveau', { stats: { classement: 99 } })),
    );
    await assertFails(
      db('nouveau').doc('users/nouveau').set(profile('nouveau', { status: 'blocked' })),
    );
  });

  test('personne ne cree le profil d\'un autre, meme un admin', async () => {
    await assertFails(db('admin1').doc('users/autre').set(profile('autre')));
  });
});

describe('users : role (ecrit uniquement par la Cloud Function)', () => {
  test('un utilisateur ne peut pas modifier son propre role', async () => {
    await assertFails(db('user1').doc('users/user1').update({ role: 'admin' }));
    await assertFails(db('sansRole').doc('users/sansRole').update({ role: 'user' }));
  });

  test('un admin ne modifie pas un role directement, ni le sien', async () => {
    await assertFails(db('admin1').doc('users/user1').update({ role: 'imprimerie' }));
    await assertFails(db('admin1').doc('users/admin1').update({ role: 'user' }));
  });
});

describe('users : statut', () => {
  test('un admin bloque un autre compte', async () => {
    await assertSucceeds(db('admin1').doc('users/user1').update({ status: 'blocked' }));
  });

  test('un admin ne se bloque pas lui-meme', async () => {
    await assertFails(db('admin1').doc('users/admin1').update({ status: 'blocked' }));
  });

  test('un statut inconnu est refuse', async () => {
    await assertFails(db('admin1').doc('users/user1').update({ status: 'vip' }));
  });

  test('un admin bloque ou un non-admin ne change aucun statut', async () => {
    await assertFails(db('adminBloque').doc('users/user1').update({ status: 'blocked' }));
    for (const uid of ['user1', 'imp1', 'sansRole']) {
      await assertFails(db(uid).doc('users/user2').update({ status: 'blocked' }));
    }
  });

  test('un compte bloque ne peut pas se debloquer lui-meme', async () => {
    await assertFails(db('adminBloque').doc('users/adminBloque').update({ status: 'active' }));
  });

  test('aucune suppression physique de profil', async () => {
    await assertFails(db('admin1').doc('users/user1').delete());
    await assertFails(db('user1').doc('users/user1').delete());
  });
});

describe('users : compteurs', () => {
  const bump = (field, by = 1) => ({
    [`stats.${field}`]: FieldValue.increment(by),
    'stats.lastActivityAt': FieldValue.serverTimestamp(),
  });

  // Depuis l'étape 3, impressions et duplications sont comptées par les
  // Cloud Functions : plus aucun rôle n'incrémente ces compteurs lui-même.
  test("compteurs d'impression et de duplication : serveur uniquement", async () => {
    for (const field of ['classement', 'duplication', 'impressionsConfirmees', 'reimpressions']) {
      for (const uid of ['user1', 'imp1', 'admin1']) {
        await assertFails(db(uid).doc(`users/${uid}`).update(bump(field)));
      }
    }
  });

  test('OCR de maintenance : compte par un admin uniquement', async () => {
    await assertSucceeds(db('admin1').doc('users/admin1').update(bump('ocr')));
    await assertFails(db('user1').doc('users/user1').update(bump('ocr')));
  });

  test('sans role ou role inconnu : aucun compteur', async () => {
    await assertFails(db('sansRole').doc('users/sansRole').update(bump('ocr')));
    await assertFails(db('roleInconnu').doc('users/roleInconnu').update(bump('ocr')));
  });

  test('un compteur ne peut pas baisser ni etre falsifie en date', async () => {
    await assertFails(db('admin1').doc('users/admin1').update(bump('ocr', -2)));
    await assertFails(
      db('admin1').doc('users/admin1').update({
        'stats.ocr': FieldValue.increment(1),
        'stats.lastActivityAt': Timestamp.fromDate(new Date('2020-01-01')),
      }),
    );
  });

  test('impossible de toucher aux compteurs d\'un autre', async () => {
    await assertFails(db('user1').doc('users/user2').update(bump('classement')));
  });

  test('impossible de changer son nom d\'utilisateur', async () => {
    await assertFails(db('user1').doc('users/user1').update({ username: 'admin_un' }));
  });

  test('un admin remet a zero les compteurs d\'un autre, sans pouvoir les augmenter', async () => {
    await assertSucceeds(
      db('admin1').doc('users/user1').update({
        'stats.classement': 0,
        'stats.duplication': 0,
        'stats.ocr': 0,
        'stats.impressionsConfirmees': 0,
        'stats.reimpressions': 0,
      }),
    );
    await assertFails(db('admin1').doc('users/user2').update({ 'stats.classement': 500 }));
    await assertFails(
      db('admin1').doc('users/user2').update({ 'stats.impressionsConfirmees': 500 }),
    );
  });
});

describe('activity_feed', () => {
  const entry = (uid, action, count, extra = {}) => ({
    userId: uid,
    username: PROFILES[uid].username,
    action,
    details: 'Test',
    count,
    timestamp: FieldValue.serverTimestamp(),
    ...extra,
  });

  test('Impression, Duplication et Classement : publies par le serveur uniquement', async () => {
    for (const [uid, action] of [
      ['user1', 'Classement'],
      ['user1', 'Impression'],
      ['imp1', 'Duplication'],
      ['admin1', 'Impression'],
    ]) {
      await assertFails(db(uid).collection('activity_feed').add(entry(uid, action, 4)));
    }
  });

  test('actions admin et OCR de maintenance : admin uniquement', async () => {
    await assertSucceeds(db('admin1').collection('activity_feed').add(entry('admin1', 'Blocage', null)));
    await assertSucceeds(db('admin1').collection('activity_feed').add(entry('admin1', 'OCR', 3)));
    await assertFails(db('user1').collection('activity_feed').add(entry('user1', 'OCR', 3)));
  });

  test('actions admin interdites aux autres roles ; Modif Role reservee au serveur', async () => {
    await assertFails(db('user1').collection('activity_feed').add(entry('user1', 'Blocage', null)));
    await assertFails(db('admin1').collection('activity_feed').add(entry('admin1', 'Modif Role', null)));
  });

  test('sans role, bloque, ou au nom d\'un autre : refuse', async () => {
    await assertFails(db('sansRole').collection('activity_feed').add(entry('sansRole', 'OCR', 1)));
    await assertFails(db('adminBloque').collection('activity_feed').add(entry('adminBloque', 'Blocage', null)));
    await assertFails(
      db('admin1').collection('activity_feed').add(entry('admin1', 'Blocage', null, { userId: 'admin2' })),
    );
    await assertFails(
      db('admin1').collection('activity_feed').add(entry('admin1', 'Blocage', null, { username: 'admin_deux' })),
    );
  });

  test('horodatage client ou champ supplementaire refuses', async () => {
    await assertFails(
      db('admin1').collection('activity_feed').add(
        entry('admin1', 'Blocage', null, { timestamp: Timestamp.fromDate(new Date('2020-01-01')) }),
      ),
    );
    await assertFails(
      db('admin1').collection('activity_feed').add(entry('admin1', 'Blocage', null, { valide: true })),
    );
  });

  test('journal en ajout seul : ni modification ni suppression, meme admin', async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).doc('activity_feed/existant').update({ count: 300 }));
      await assertFails(db(uid).doc('activity_feed/existant').delete());
    }
  });

  test('lecture du flux reservee aux admins actifs', async () => {
    await assertSucceeds(db('admin1').collection('activity_feed').get());
    await assertFails(db('user1').collection('activity_feed').get());
    await assertFails(db('adminBloque').collection('activity_feed').get());
  });
});

describe('cards : historique central', () => {
  test('user et admin lisent une carte par son identifiant, y compris inexistante', async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertSucceeds(db(uid).doc('cards/matricule_ETU-0001').get());
      await assertSucceeds(db(uid).doc('cards/matricule_INCONNU').get());
    }
  });

  test('imprimerie, sans role, bloque ou anonyme : aucune lecture', async () => {
    for (const uid of ['imp1', 'sansRole', 'roleInconnu', 'adminBloque', null]) {
      await assertFails(db(uid).doc('cards/matricule_ETU-0001').get());
    }
  });

  test("seul un admin liste l'historique", async () => {
    await assertSucceeds(db('admin1').collection('cards').get());
    await assertFails(db('user1').collection('cards').get());
  });

  test('aucune ecriture client, meme admin', async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).doc('cards/matricule_ETU-0002').set({ printCount: 0 }));
      await assertFails(db(uid).doc('cards/matricule_ETU-0001').update({ printCount: 0 }));
      await assertFails(db(uid).doc('cards/matricule_ETU-0001').delete());
    }
  });
});

describe("lots et journaux d'impression", () => {
  test('le proprietaire et les admins lisent un lot, pas les autres', async () => {
    await assertSucceeds(db('user1').doc('batches/lot_u1').get());
    await assertSucceeds(db('admin1').doc('batches/lot_u1').get());
    for (const uid of ['user2', 'imp1', 'sansRole', 'adminBloque']) {
      await assertFails(db(uid).doc('batches/lot_u1').get());
    }
  });

  test('un user ne liste que ses propres lots', async () => {
    await assertSucceeds(
      db('user1').collection('batches').where('ownerUid', '==', 'user1').get(),
    );
    await assertFails(db('user1').collection('batches').get());
  });

  test('aucune ecriture client sur les lots (transitions via le serveur)', async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).doc('batches/lot_u1').update({ status: 'impression_confirmee' }));
      await assertFails(db(uid).collection('batches').add({ ownerUid: uid, status: 'controle' }));
      await assertFails(db(uid).doc('batches/lot_u1').delete());
    }
  });

  test("journal d'impression : ni creation, ni modification, ni suppression client", async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).collection('print_events').add({ operatorUid: uid, kind: 'print' }));
      await assertFails(db(uid).doc('print_events/evt_u1').update({ reason: 'modifie' }));
      await assertFails(db(uid).doc('print_events/evt_u1').delete());
      await assertFails(db(uid).doc('duplication_events/dup_imp').update({ copies: 1 }));
      await assertFails(db(uid).doc('duplication_events/dup_imp').delete());
    }
  });

  test('lecture du journal : operateur concerne et admins', async () => {
    await assertSucceeds(db('user1').doc('print_events/evt_u1').get());
    await assertSucceeds(db('admin1').doc('print_events/evt_u1').get());
    await assertFails(db('user2').doc('print_events/evt_u1').get());
    await assertSucceeds(db('imp1').doc('duplication_events/dup_imp').get());
    await assertFails(db('user1').doc('duplication_events/dup_imp').get());
  });
});

describe('rapports : destinataires et envois', () => {
  const recipient = (extra = {}) => ({
    label: 'Comptabilite',
    chatId: '-100123',
    kinds: ['audit', 'final'],
    active: true,
    ...extra,
  });

  test('seul un admin actif gere les destinataires', async () => {
    await assertSucceeds(db('admin1').collection('report_recipients').get());
    await assertSucceeds(db('admin1').collection('report_recipients').add(recipient()));
    await assertSucceeds(db('admin1').doc('report_recipients/direction').update({ active: false }));
    await assertSucceeds(db('admin1').doc('report_recipients/direction').delete());
    for (const uid of ['user1', 'imp1', 'adminBloque']) {
      await assertFails(db(uid).collection('report_recipients').get());
      await assertFails(db(uid).collection('report_recipients').add(recipient()));
    }
  });

  test('destinataire invalide ou token dans Firestore : refuse', async () => {
    for (const extra of [
      { chatId: 'pas un chat' },
      { kinds: ['tout'] },
      { kinds: [] },
      { label: '' },
      { token: '123456:ABC' },
    ]) {
      await assertFails(db('admin1').collection('report_recipients').add(recipient(extra)));
    }
  });

  test('envois de rapports : lecture admin ou proprietaire du lot, aucune ecriture client', async () => {
    await assertSucceeds(db('admin1').doc('report_dispatches/lot_u1_final').get());
    await assertSucceeds(db('user1').doc('report_dispatches/lot_u1_final').get());
    await assertFails(db('user2').doc('report_dispatches/lot_u1_final').get());
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).doc('report_dispatches/lot_u1_final').update({ status: 'sent' }));
      await assertFails(db(uid).doc('report_dispatches/lot_u1_final').delete());
      await assertFails(db(uid).collection('report_dispatches').add({ ownerUid: uid, status: 'sent' }));
    }
  });

  test('echec de rapport : publie par le serveur uniquement', async () => {
    await assertFails(
      db('admin1').collection('activity_feed').add({
        userId: 'admin1', username: 'admin_un', action: 'Echec Rapport',
        details: 'x', count: null, timestamp: FieldValue.serverTimestamp(),
      }),
    );
  });
});
