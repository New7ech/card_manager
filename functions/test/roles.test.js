// Tests unitaires de la politique de changement de rôle (données fictives).
const test = require('node:test');
const assert = require('node:assert/strict');

const { validateRoleChange } = require('../roles');

const admin = { role: 'admin', status: 'active', username: 'admin_test' };
const base = {
  caller: admin,
  callerUid: 'uid-admin',
  targetUid: 'uid-cible',
  target: { role: 'user', status: 'active', username: 'jean_martin' },
  newRole: 'imprimerie',
  activeAdminCount: 1,
};

test('un admin actif peut changer le role d\'un autre compte', () => {
  assert.equal(validateRoleChange(base), null);
});

test('un compte sans role peut recevoir un role', () => {
  assert.equal(
    validateRoleChange({ ...base, target: { status: 'active' } }),
    null,
  );
});

for (const caller of [
  { role: 'user', status: 'active' },
  { role: 'imprimerie', status: 'active' },
  { role: 'admin', status: 'blocked' },
  { status: 'active' },
  null,
]) {
  test(`refus pour l'appelant ${JSON.stringify(caller)}`, () => {
    assert.equal(
      validateRoleChange({ ...base, caller }).code,
      'permission-denied',
    );
  });
}

test('refus de modifier son propre role', () => {
  const error = validateRoleChange({ ...base, targetUid: 'uid-admin' });
  assert.equal(error.code, 'permission-denied');
});

test('refus d\'un role inconnu', () => {
  for (const newRole of ['superadmin', '', 'Admin']) {
    assert.equal(
      validateRoleChange({ ...base, newRole }).code,
      'invalid-argument',
    );
  }
});

test('refus si la cible est introuvable', () => {
  assert.equal(validateRoleChange({ ...base, target: null }).code, 'not-found');
});

test('le dernier administrateur actif ne peut pas etre retrograde', () => {
  const error = validateRoleChange({
    ...base,
    target: { role: 'admin', status: 'active' },
    newRole: 'user',
    activeAdminCount: 1,
  });
  assert.equal(error.code, 'failed-precondition');
});

test('un administrateur peut etre retrograde s\'il en reste un autre', () => {
  assert.equal(
    validateRoleChange({
      ...base,
      target: { role: 'admin', status: 'active' },
      newRole: 'user',
      activeAdminCount: 2,
    }),
    null,
  );
});
