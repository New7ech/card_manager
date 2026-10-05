// Audit des rôles AVANT la publication des nouvelles règles — LECTURE SEULE.
// Ce script n'écrit rien : il liste les comptes qui perdront l'accès
// (rôle absent ou inconnu) pour qu'un admin leur attribue un rôle.
//
// Production (identifiants Google du projet requis) :
//   gcloud auth application-default login
//   node functions/scripts/audit-roles.js gestioncarte-8c596
// Émulateur :
//   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 node functions/scripts/audit-roles.js demo-card-manager

const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { VALID_ROLES } = require('../roles');

async function auditRoles(db) {
  const snap = await db.collection('users').get();
  const report = { total: snap.size, parRole: {}, sansAcces: [], adminsActifs: 0 };
  for (const doc of snap.docs) {
    const { role, status, username } = doc.data();
    const key = VALID_ROLES.includes(role) ? role : role ? `inconnu:${role}` : 'absent';
    report.parRole[key] = (report.parRole[key] ?? 0) + 1;
    if (!VALID_ROLES.includes(role) && status === 'active') {
      report.sansAcces.push({ uid: doc.id, username: username ?? '', role: role ?? null });
    }
    if (role === 'admin' && status === 'active') report.adminsActifs++;
  }
  return report;
}

if (require.main === module) {
  const projectId = process.argv[2];
  if (!projectId) {
    console.error('Usage : node functions/scripts/audit-roles.js <projectId>');
    process.exit(1);
  }
  initializeApp({ projectId });
  auditRoles(getFirestore())
    .then((report) => {
      console.log(JSON.stringify(report, null, 2));
      if (report.adminsActifs === 0) {
        console.error('ATTENTION : aucun administrateur actif. Promouvoir un compte dans la console.');
      }
    })
    .catch((e) => {
      console.error('Audit impossible :', e.message);
      process.exit(1);
    });
}

module.exports = { auditRoles };
