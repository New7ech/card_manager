// Tests des règles Firestore sur l'émulateur, avec des comptes fictifs.
// Les chemins sont ceux d'une organisation (`users/x` = `orgs/A/members/x`,
// voir layouts.js).
// Lancement depuis la racine du dépôt :
//   firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix firestore_tests test"
const { describe, test, before, after, beforeEach } = require('node:test');
const { assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app');
require('firebase/compat/firestore');
const { offer, adminAction, JOURNAL_END } = require('../lot_client');

const { FieldValue, Timestamp } = firebase.firestore;

module.exports = (layout) => {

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
  layout.scope((uid ? env.authenticatedContext(uid) : env.unauthenticatedContext()).firestore());

/** Action de admin1 sur un membre, avec sa trace. */
const act = (target, action, data, logPatch) =>
  adminAction(db('admin1'), 'admin1', 'admin_un', `users/${target}`, action, target, data, logPatch);

before(async () => {
  env = await layout.initialize();
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    await ctx.firestore().doc('orgs/org-a').set({ name: 'A', ...offer() });
    const fs = layout.scope(ctx.firestore());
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
      await assertFails(db(uid).collection('users').limit(500).get());
    }
  });

  test('un admin actif liste les utilisateurs, pas un admin bloque', async () => {
    await assertSucceeds(db('admin1').collection('users').limit(500).get());
    await assertFails(db('adminBloque').collection('users').limit(500).get());
  });

  test('un visiteur non connecte ne lit rien', async () => {
    await assertFails(db(null).doc('users/user1').get());
  });
});

// Inscription : uniquement par invitation, voir orgs.test.js.

describe('users : role (attribue par un admin, jamais par soi-meme)', () => {
  test('un utilisateur ne peut pas modifier son propre role', async () => {
    await assertFails(db('user1').doc('users/user1').update({ role: 'admin' }));
    await assertFails(db('sansRole').doc('users/sansRole').update({ role: 'user' }));
  });

  test("un admin attribue l'un des trois roles a un autre compte", async () => {
    for (const role of ['imprimerie', 'admin', 'user']) {
      await assertSucceeds(act('sansRole', 'Modif Role', { role }));
    }
  });

  test('un admin ne modifie pas son propre role, ni un role inconnu', async () => {
    await assertFails(act('admin1', 'Modif Role', { role: 'user' }));
    await assertFails(act('user1', 'Modif Role', { role: 'superadmin' }));
  });

  test('un admin bloque ou un non-admin ne change aucun role', async () => {
    await assertFails(db('adminBloque').doc('users/user1').update({ role: 'admin' }));
    for (const uid of ['user1', 'imp1']) {
      await assertFails(db(uid).doc('users/user2').update({ role: 'admin' }));
    }
  });
});

describe('users : statut', () => {
  test('un admin bloque un autre compte', async () => {
    await assertSucceeds(act('user1', 'Blocage', { status: 'blocked' }));
  });

  test('un admin ne se bloque pas lui-meme', async () => {
    await assertFails(act('admin1', 'Blocage', { status: 'blocked' }));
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

describe('actions admin : jamais sans trace', () => {
  test('changement sans trace refuse', async () => {
    const user = db('admin1').doc('users/user1');
    await assertFails(user.update({ status: 'blocked' }));
    await assertFails(user.update({ role: 'admin' }));
    await assertFails(user.update({ 'stats.ocr': 0 }));
    await assertFails(user.update({ status: 'blocked', adminLogId: 'inexistant' }));
    await assertFails(user.update({ status: 'blocked', adminLogId: 'existant' }));
  });

  test('trace d\'une autre action ou d\'un autre compte refusee', async () => {
    await assertFails(act('user1', 'Deblocage', { status: 'blocked' }));
    await assertFails(act('user1', 'Blocage', { status: 'blocked' }, { refId: 'user2' }));
    await assertFails(act('user1', 'Blocage', { status: 'blocked', role: 'admin' }));
  });

  test('une trace ne sert pas deux fois', async () => {
    await assertSucceeds(act('user1', 'Blocage', { status: 'blocked' }));
    await assertSucceeds(act('user1', 'Deblocage', { status: 'active' }));
    const log = (await db('admin1').collection('activity_feed').where('action', '==', 'Blocage').limit(500).get()).docs[0];
    await assertFails(
      db('admin1').doc('users/user1').update({ status: 'blocked', adminLogId: log.id }));
  });
});

describe('users : compteurs', () => {
  const bump = (field, by = 1) => ({
    [`stats.${field}`]: FieldValue.increment(by),
    'stats.lastActivityAt': FieldValue.serverTimestamp(),
  });

  // Impressions et duplications sont calculées à partir des lots et du
  // journal : plus aucun rôle n'incrémente ces compteurs lui-même.
  test("compteurs d'impression et de duplication : jamais modifiables", async () => {
    for (const field of ['classement', 'duplication', 'impressionsConfirmees', 'reimpressions']) {
      for (const uid of ['user1', 'imp1', 'admin1']) {
        await assertFails(db(uid).doc(`users/${uid}`).update(bump(field)));
      }
    }
  });

  test('OCR (scanner PDF) : compte par un admin ou un user, pas l\'imprimerie', async () => {
    await assertSucceeds(db('admin1').doc('users/admin1').update(bump('ocr')));
    await assertSucceeds(db('user1').doc('users/user1').update(bump('ocr')));
    await assertFails(db('imp1').doc('users/imp1').update(bump('ocr')));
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
      act('user1', 'Reinitialisation Stats', {
        'stats.classement': 0,
        'stats.duplication': 0,
        'stats.ocr': 0,
        'stats.impressionsConfirmees': 0,
        'stats.reimpressions': 0,
      }),
    );
    await assertFails(act('user2', 'Reinitialisation Stats', { 'stats.classement': 500 }));
    await assertFails(
      act('user2', 'Reinitialisation Stats', { 'stats.impressionsConfirmees': 500 }),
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
    expireAt: JOURNAL_END(),
    ...extra,
  });

  test('Classement refuse ; Impression et Duplication sans reference valide refusees', async () => {
    await assertFails(db('user1').collection('activity_feed').add(entry('user1', 'Classement', 4)));
    await assertFails(db('user1').collection('activity_feed').add(entry('user1', 'Impression', 4)));
    await assertFails(
      db('user1').collection('activity_feed').add(entry('user1', 'Impression', 4, { refId: 'lot_u1' })),
    );
    await assertFails(
      db('imp1').collection('activity_feed').add(entry('imp1', 'Duplication', 4, { refId: 'inexistant' })),
    );
  });

  test('actions admin : admin uniquement ; OCR : admin et user', async () => {
    await assertSucceeds(db('admin1').collection('activity_feed').add(entry('admin1', 'Blocage', null)));
    await assertSucceeds(db('admin1').collection('activity_feed').add(entry('admin1', 'OCR', 3)));
    await assertSucceeds(db('user1').collection('activity_feed').add(entry('user1', 'OCR', 3)));
    await assertFails(db('imp1').collection('activity_feed').add(entry('imp1', 'OCR', 3)));
  });

  test('actions admin (dont Modif Role) interdites aux autres roles', async () => {
    await assertFails(db('user1').collection('activity_feed').add(entry('user1', 'Blocage', null)));
    await assertFails(db('user1').collection('activity_feed').add(entry('user1', 'Modif Role', null)));
    await assertSucceeds(db('admin1').collection('activity_feed').add(entry('admin1', 'Modif Role', null)));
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

  test('journal en ajout seul : ni modification ni suppression recente, meme admin', async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).doc('activity_feed/existant').update({ count: 300 }));
      await assertFails(db(uid).doc('activity_feed/existant').delete());
    }
  });

  test('lecture du flux reservee aux admins actifs', async () => {
    await assertSucceeds(db('admin1').collection('activity_feed').limit(500).get());
    await assertFails(db('user1').collection('activity_feed').limit(500).get());
    await assertFails(db('adminBloque').collection('activity_feed').limit(500).get());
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
    await assertSucceeds(db('admin1').collection('cards').limit(500).get());
    await assertFails(db('user1').collection('cards').limit(500).get());
  });

  test('aucune ecriture directe hors confirmation de lot, meme admin', async () => {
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
      db('user1').collection('batches').where('ownerUid', '==', 'user1').limit(500).get(),
    );
    await assertFails(db('user1').collection('batches').limit(500).get());
  });

  test('aucun saut d\'etat ni lot mal forme ni suppression recente', async () => {
    for (const uid of ['user1', 'admin1']) {
      await assertFails(db(uid).doc('batches/lot_u1').update({ status: 'impression_confirmee' }));
      await assertFails(db(uid).collection('batches').add({ ownerUid: uid, status: 'controle' }));
      await assertFails(db(uid).doc('batches/lot_u1').delete());
    }
  });

  test("journal d'impression : ni creation isolee, ni modification, ni suppression recente", async () => {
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

};
