// Cloud Functions de card_manager.
// Déploiement : firebase deploy --only functions (formule Blaze requise).

const { onCall, HttpsError } = require('firebase-functions/v2/https');
const {
  onDocumentCreated,
  onDocumentUpdated,
} = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { defineSecret } = require('firebase-functions/params');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');

const { validateRoleChange } = require('./roles');
const { BatchError } = require('./batches');
const batchOps = require('./batch_ops');
const reports = require('./reports');
const { purgeExpired } = require('./retention');

// Token du bot : uniquement dans Secret Manager
// (firebase functions:secrets:set TELEGRAM_BOT_TOKEN). Jamais dans le dépôt,
// ni dans Firestore, ni sur les appareils.
const telegramToken = defineSecret('TELEGRAM_BOT_TOKEN');

initializeApp();

/**
 * Change le rôle d'un utilisateur. Seul point d'écriture du champ `role`
 * (les règles Firestore l'interdisent à tous les clients).
 * Tout est relu en transaction : deux admins qui se rétrogradent mutuellement
 * en même temps ne peuvent pas laisser l'application sans administrateur.
 */
exports.setUserRole = onCall(async (request) => {
  const callerUid = request.auth?.uid;
  if (!callerUid) {
    throw new HttpsError('unauthenticated', 'Connexion requise.');
  }

  const { uid: targetUid, role: newRole } = request.data ?? {};
  if (typeof targetUid !== 'string' || typeof newRole !== 'string') {
    throw new HttpsError('invalid-argument', 'Parametres uid et role requis.');
  }

  const db = getFirestore();
  const callerRef = db.doc(`users/${callerUid}`);
  const targetRef = db.doc(`users/${targetUid}`);
  const activeAdmins = db
    .collection('users')
    .where('role', '==', 'admin')
    .where('status', '==', 'active');

  await db.runTransaction(async (tx) => {
    const [callerSnap, targetSnap, adminsSnap] = await Promise.all([
      tx.get(callerRef),
      tx.get(targetRef),
      tx.get(activeAdmins),
    ]);
    const caller = callerSnap.exists ? callerSnap.data() : null;
    const target = targetSnap.exists ? targetSnap.data() : null;

    const error = validateRoleChange({
      caller,
      callerUid,
      targetUid,
      target,
      newRole,
      activeAdminCount: adminsSnap.size,
    });
    if (error) throw new HttpsError(error.code, error.message);

    tx.update(targetRef, {
      role: newRole,
      updatedAt: FieldValue.serverTimestamp(),
    });
    tx.create(db.collection('activity_feed').doc(), {
      userId: callerUid,
      username: caller.username ?? 'admin',
      action: 'Modif Role',
      details: `Role de ${target.username ?? targetUid} change en : ${newRole}`,
      count: null,
      timestamp: FieldValue.serverTimestamp(),
    });
  });

  return { ok: true };
});

// Enveloppe commune : authentification obligatoire, erreurs métier
// converties en HttpsError (messages en français pour l'application).
function batchCallable(operation, options = {}) {
  return onCall(options, async (request) => {
    const callerUid = request.auth?.uid;
    if (!callerUid) {
      throw new HttpsError('unauthenticated', 'Connexion requise.');
    }
    try {
      return await operation(getFirestore(), callerUid, request.data);
    } catch (e) {
      if (e instanceof BatchError) {
        throw new HttpsError(e.code, e.message, e.details);
      }
      throw e;
    }
  });
}

/** Lot : brouillon -> contrôlé (historique relu sur le serveur). */
exports.submitBatch = batchCallable(batchOps.submitBatch);

/** Lot : transitions hors confirmation (voir batch_state.js). */
exports.transitionBatch = batchCallable(batchOps.transitionBatch);

/** Lot : confirmation d'impression atomique + journal print_events. */
exports.confirmBatch = batchCallable(batchOps.confirmBatch);

/** Carte de visite : trace d'une duplication. */
exports.recordDuplication = batchCallable(batchOps.recordDuplication);

/**
 * Rapport final (bouton « Envoyer le rapport ») ou nouvelle tentative du
 * rapport d'audit par un admin. Idempotent : voir reports.js.
 */
exports.sendReport = batchCallable(
  (db, callerUid, data) =>
    reports.requestReport(db, callerUid, data, { token: telegramToken.value() }),
  { secrets: [telegramToken] },
);

/** Rapport d'audit automatique à la confirmation d'un lot. */
exports.onBatchConfirmed = onDocumentUpdated(
  { document: 'batches/{batchId}', secrets: [telegramToken] },
  async (event) => {
    const before = event.data.before.data();
    const after = event.data.after.data();
    if (before?.status === 'impression_confirmee' || after?.status !== 'impression_confirmee') {
      return;
    }
    await reports.dispatchBatchReport({
      db: getFirestore(),
      batchId: event.params.batchId,
      kind: 'audit',
      token: telegramToken.value(),
    });
  },
);

/** Nouveau compte : prévient les admins qu'un rôle est à attribuer. */
exports.onUserCreated = onDocumentCreated(
  { document: 'users/{uid}', secrets: [telegramToken] },
  async (event) => {
    const user = event.data?.data() ?? {};
    await reports.dispatchReport({
      db: getFirestore(),
      dispatchId: `signup_${event.params.uid}`,
      kind: 'audit',
      text:
        `[Audit] Nouveau compte : ${user.username ?? event.params.uid}\n` +
        'Aucun role attribue : a definir dans le panneau administrateur.',
      ownerUid: event.params.uid,
      ownerName: user.username,
      token: telegramToken.value(),
    });
  },
);

/** Purge quotidienne : rétention de 4 mois (voir retention.js). */
exports.purgeRetention = onSchedule(
  { schedule: 'every day 03:00', timeZone: 'UTC' },
  async () => {
    const result = await purgeExpired(getFirestore());
    console.log('Purge de retention', JSON.stringify(result));
  },
);
