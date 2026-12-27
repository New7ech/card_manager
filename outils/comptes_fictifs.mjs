// Crée des comptes fictifs dans les émulateurs Firebase locaux.
//   node outils/comptes_fictifs.mjs
// N'accepte aucune adresse : seul 127.0.0.1 est utilisé, sur un projet « demo- ».
const PROJECT = 'demo-card-manager';
const AUTH = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const STORE = `http://127.0.0.1:8080/v1/projects/${PROJECT}/databases/(default)/documents`;
const PASSWORD = 'fictif-123456';
const ORG = 'imprimerie-fictive';
const ACCOUNTS = {
  admin_fictif: 'admin',
  operateur_fictif: 'user',
  imprimerie_fictif: 'imprimerie',
};
// Super-admin : se connecte avec cette adresse, sans organisation.
const PLATFORM_EMAIL = 'super-admin@exemple.test';

async function call(url, method, body, headers = {}) {
  const res = await fetch(url, {
    method,
    headers: { 'content-type': 'application/json', ...headers },
    body: JSON.stringify(body),
  });
  return { ok: res.ok, data: await res.json() };
}

const string = (v) => ({ stringValue: v });

const now = () => ({ timestampValue: new Date().toISOString() });

async function account(email) {
  const credentials = { email, password: PASSWORD, returnSecureToken: true };
  let res = await call(`${AUTH}/accounts:signUp?key=fictif`, 'POST', credentials);
  if (!res.ok && res.data.error?.message === 'EMAIL_EXISTS') {
    res = await call(`${AUTH}/accounts:signInWithPassword?key=fictif`, 'POST', credentials);
  }
  if (!res.ok) throw new Error(`${email} : ${JSON.stringify(res.data)}`);
  return res.data.localId;
}

// « Bearer owner » : accès administrateur, reconnu par l'émulateur seulement.
async function write(path, fields) {
  const res = await call(`${STORE}/${path}`, 'PATCH', { fields }, { authorization: 'Bearer owner' });
  if (!res.ok) throw new Error(`${path} : ${JSON.stringify(res.data)}`);
}

await write(`orgs/${ORG}`, {
  name: string('Imprimerie Fictive'), createdAt: now(), updatedAt: now(),
  plan: string('atelier'), quotaCards: { integerValue: '2500' }, quotaMode: string('mois'),
  quotaId: string('offre-202612010000'), suspended: { booleanValue: false },
  offerEndsAt: { timestampValue: new Date(Date.now() + 365 * 864e5).toISOString() },
});
for (const [username, role] of Object.entries(ACCOUNTS)) {
  const uid = await account(`${username}@${ORG}.cardmanager.internal`);
  await write(`orgs/${ORG}/members/${uid}`, {
    uid: string(uid),
    username: string(username),
    role: string(role),
    status: string('active'),
    provider: string('password'),
    createdAt: now(),
  });
  await write(`orgs/${ORG}/usernames/${username}`, { uid: string(uid) });
  await write(`users/${uid}`, { orgId: string(ORG), createdAt: now() });
  console.log(`${username} (${role}) : prêt`);
}
await write(`platform_admins/${await account(PLATFORM_EMAIL)}`, {});
console.log(`${PLATFORM_EMAIL} (super-admin) : prêt`);
console.log(`Organisation : ${ORG}`);
console.log(`Mot de passe commun, fictif : ${PASSWORD}`);
