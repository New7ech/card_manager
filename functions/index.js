// Cloud Functions de card_manager.
// Déploiement : firebase deploy --only functions (formule Blaze requise).

const { onCall, HttpsError } = require('firebase-functions/v2/https');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');

const { validateRoleChange } = require('./roles');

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
