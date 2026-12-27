// Accès aux règles et chemins d'organisation, communs à tous les tests.
const fs = require('node:fs');
const path = require('node:path');
const { initializeTestEnvironment } = require('@firebase/rules-unit-testing');

const readRules = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

// Une base par fichier de tests (node lance chaque fichier dans son propre
// processus) : les fichiers peuvent ainsi tourner en parallèle.
const projectId = `demo-card-manager-${process.pid}`;

const initialize = (rules) =>
  initializeTestEnvironment({
    projectId,
    firestore: { rules, host: '127.0.0.1', port: 8080 },
  });

/** Client limité à une organisation : `users/x` devient `orgs/A/members/x`. */
function scopeTo(orgId, store) {
  const full = (p) => `orgs/${orgId}/${p.replace(/^users(?=\/|$)/, 'members')}`;
  return {
    org: store.doc(`orgs/${orgId}`),
    doc: (p) => store.doc(full(p)),
    collection: (p) => store.collection(full(p)),
    runTransaction: (fn) => store.runTransaction(fn),
    batch: () => store.batch(),
  };
}

module.exports = {
  readRules,
  initialize,
  scopeTo,
  orgs: {
    initialize: () => initialize(readRules('firestore.rules')),
    scope: (store) => scopeTo('org-a', store),
  },
};
