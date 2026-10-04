// Politique des rôles côté serveur. Matrice identique à
// lib/core/services/role_policy.dart et firestore.rules.

const VALID_ROLES = ['admin', 'imprimerie', 'user'];

/**
 * Vérifie une demande de changement de rôle.
 * Retourne `null` si elle est recevable, sinon `{ code, message }` où `code`
 * est un code d'erreur HttpsError.
 */
function validateRoleChange({
  caller,
  callerUid,
  targetUid,
  target,
  newRole,
  activeAdminCount,
}) {
  if (!caller || caller.status !== 'active' || caller.role !== 'admin') {
    return {
      code: 'permission-denied',
      message: 'Seul un administrateur actif peut modifier les roles.',
    };
  }
  if (callerUid === targetUid) {
    return {
      code: 'permission-denied',
      message: 'Vous ne pouvez pas modifier votre propre role.',
    };
  }
  if (!VALID_ROLES.includes(newRole)) {
    return { code: 'invalid-argument', message: `Role inconnu : ${newRole}.` };
  }
  if (!target) {
    return { code: 'not-found', message: 'Utilisateur introuvable.' };
  }
  if (target.role === newRole) {
    return {
      code: 'failed-precondition',
      message: 'Cet utilisateur a deja ce role.',
    };
  }
  const targetIsActiveAdmin =
    target.role === 'admin' && target.status === 'active';
  if (targetIsActiveAdmin && newRole !== 'admin' && activeAdminCount <= 1) {
    return {
      code: 'failed-precondition',
      message: 'Impossible de retrograder le dernier administrateur.',
    };
  }
  return null;
}

module.exports = { VALID_ROLES, validateRoleChange };
