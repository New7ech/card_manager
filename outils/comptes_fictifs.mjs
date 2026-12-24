// Crée des comptes fictifs dans les émulateurs Firebase locaux.
//   node outils/comptes_fictifs.mjs
// N'accepte aucune adresse : seul 127.0.0.1 est utilisé, sur un projet « demo- ».
const PROJECT = 'demo-card-manager';
const AUTH = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const STORE = `http://127.0.0.1:8080/v1/projects/${PROJECT}/databases/(default)/documents`;
const PASSWORD = 'fictif-123456';
const ACCOUNTS = { admin_fictif: 'admin', operateur_fictif: 'user', imprimerie_fictif: 'imprimerie' };

async function call(url, method, body, headers = {}) {
  const res = await fetch(url, {
    method,
    headers: { 'content-type': 'application/json', ...headers },
    body: JSON.stringify(body),
  });
  return { ok: res.ok, data: await res.json() };
}

const string = (v) => ({ stringValue: v });

for (const [username, role] of Object.entries(ACCOUNTS)) {
  const credentials = {
    email: `${username}@cardmanager.internal`,
    password: PASSWORD,
    returnSecureToken: true,
  };
  let account = await call(`${AUTH}/accounts:signUp?key=fictif`, 'POST', credentials);
  if (!account.ok && account.data.error?.message === 'EMAIL_EXISTS') {
    account = await call(`${AUTH}/accounts:signInWithPassword?key=fictif`, 'POST', credentials);
  }
  if (!account.ok) throw new Error(`${username} : ${JSON.stringify(account.data)}`);
  const uid = account.data.localId;
  // « Bearer owner » : accès administrateur, reconnu par l'émulateur seulement.
  const profile = await call(
    `${STORE}/users/${uid}`,
    'PATCH',
    {
      fields: {
        uid: string(uid),
        username: string(username),
        role: string(role),
        status: string('active'),
        provider: string('password'),
        createdAt: { timestampValue: new Date().toISOString() },
      },
    },
    { authorization: 'Bearer owner' },
  );
  if (!profile.ok) throw new Error(`${username} : ${JSON.stringify(profile.data)}`);
  console.log(`${username} (${role}) : prêt`);
}
console.log(`Mot de passe commun, fictif : ${PASSWORD}`);
