// Correspondance entre l'ancienne structure (collections communes) et la
// nouvelle (orgs/{orgId}/…). Aucun accès réseau ici.
import { createHash } from 'node:crypto';

export const JOURNAL = 120; // Jours : valeurs par défaut de retention.dart.
export const CARTES = 365;
const JOUR = 864e5;

const S = 'stringValue', I = 'integerValue', B = 'booleanValue', T = 'timestampValue', M = 'mapValue', L = 'arrayValue';

/** Champs connus de l'ancienne app ; « ? » : facultatif. */
export const ANCIEN = {
  users: { uid: S, username: S, status: S, 'role?': S, 'email?': S, 'provider?': S, 'createdAt?': T, 'lastLoginAt?': T, 'updatedAt?': T, 'stats?': M },
  batches: { ownerUid: S, ownerName: S, status: S, items: L, itemKeys: L, reasons: M, cardCount: I, reprintCount: I, removedCount: I, confirmedKeys: L, confirmedCount: I, createdAt: T, updatedAt: T, 'pdfSha256?': S, 'cancelReason?': S, 'confirmedAt?': T, 'confirmedByUid?': S },
  cards: { printCount: I, lastPrintedAt: T, 'idType?': S, 'firstPrintedAt?': T, 'lastPrintedByUid?': S, 'lastPrintedByName?': S, 'lastBatchId?': S, 'hasOperator?': B },
  print_events: { batchId: S, cardKey: S, idType: S, value: S, kind: S, reason: S, printIndex: I, operatorUid: S, operatorName: S, confirmedByUid: S, createdAt: T },
  duplication_events: { operatorUid: S, operatorName: S, copies: I, createdAt: T },
  reports: { batchId: S, kind: S, ownerUid: S, ownerName: S, createdByUid: S, createdAt: T, seenBy: L },
  activity_feed: { userId: S, username: S, action: S, details: S, timestamp: T, 'count?': I, 'refId?': S },
};
export const CHAMPS = Object.fromEntries(
  Object.entries(ANCIEN).map(([c, s]) => [c, Object.keys(s).map((k) => k.replace('?', ''))]));

/** Date qui dit quelle version d'un document est la plus récente. */
export const DATE = { users: 'updatedAt', batches: 'updatedAt', cards: 'lastPrintedAt' };
/** Seuls champs d'un membre suivis entre les deux projets une fois copiés. */
export const MEMBRE = ['role', 'status', 'stats', 'lastLoginAt', 'updatedAt'];

export const texte = (v) => v?.stringValue;
export const entier = (v) => Number(v?.integerValue ?? 0);
export const liste = (v) => (v?.arrayValue?.values ?? []).map(texte);
export const date = (v) => (v?.timestampValue ? Date.parse(v.timestampValue) : 0);
const horodatage = (ms) => ({ timestampValue: new Date(ms).toISOString() });
const chaine = (s) => ({ stringValue: s });

export const empreinte = (cle) => createHash('sha256').update(cle).digest('hex');
const FICTIF = '@cardmanager.internal';
const NOM = /^[a-z0-9._-]{3,30}$/;
const TERMINE = ['impression_confirmee', 'annule'];

/** Nom d'un membre dans la nouvelle app : minuscules, ou choisi dans `noms`. */
export const nomMembre = (uid, fiche, noms) => noms[uid] ?? texte(fiche.username).trim().toLowerCase();

/** Défauts des anciennes données. Rien n'est corrigé en silence. */
export function anomalies(source, noms = {}) {
  const trouvees = [];
  for (const [collection, schema] of Object.entries(ANCIEN)) {
    for (const [id, { fields }] of source[collection]) {
      const dire = (m) => trouvees.push(`${collection}/${id} : ${m}`);
      const connus = new Set();
      for (const [k, type] of Object.entries(schema)) {
        const nom = k.replace('?', '');
        connus.add(nom);
        const v = fields[nom];
        if (v === undefined || (k.endsWith('?') && 'nullValue' in v)) {
          if (!k.endsWith('?')) dire(`champ « ${nom} » absent`);
        } else if (!(type in v)) dire(`champ « ${nom} » de type inattendu`);
      }
      for (const k of Object.keys(fields)) if (!connus.has(k)) dire(`champ inconnu « ${k} »`);
    }
  }
  if (trouvees.length) return trouvees; // Les contrôles suivants supposent ces champs.

  const pris = new Map();
  for (const [uid, { fields: f }] of source.users) {
    const nom = nomMembre(uid, f, noms);
    if (texte(f.uid) !== uid) trouvees.push(`users/${uid} : uid différent`);
    if (!['active', 'blocked', 'deleted'].includes(texte(f.status))) trouvees.push(`users/${uid} : statut inconnu`);
    if (!['admin', 'user', 'imprimerie', undefined].includes(texte(f.role))) trouvees.push(`users/${uid} : rôle inconnu`);
    if (!NOM.test(nom)) trouvees.push(`users/${uid} : nom « ${nom} » refusé par la nouvelle app, à choisir avec --noms`);
    else if (pris.has(nom)) trouvees.push(`users/${uid} : nom « ${nom} » déjà pris par ${pris.get(nom)}, à choisir avec --noms`);
    pris.set(nom, uid);
  }
  for (const uid of Object.keys(noms)) if (!source.users.has(uid)) trouvees.push(`--noms : ${uid} inconnu`);
  if (![...source.users.values()].some(({ fields: f }) => texte(f.role) === 'admin' && texte(f.status) === 'active')) {
    trouvees.push('users : aucun admin actif');
  }
  for (const [id, { fields: f }] of source.batches) {
    if (!TERMINE.includes(texte(f.status))) {
      trouvees.push(`batches/${id} : lot en cours (${texte(f.status)}), à terminer ou annuler dans l'ancienne app`);
    }
    if (!source.users.has(texte(f.ownerUid))) trouvees.push(`batches/${id} : propriétaire introuvable`);
  }
  const indexMax = new Map();
  for (const [id, { fields: f }] of source.print_events) {
    const cle = texte(f.cardKey);
    if (id !== `${texte(f.batchId)}_${cle}`) trouvees.push(`print_events/${id} : identifiant incohérent`);
    if (!source.cards.has(cle)) trouvees.push(`print_events/${id} : carte absente de l'historique`);
    indexMax.set(cle, Math.max(indexMax.get(cle) ?? 0, entier(f.printIndex)));
  }
  for (const [cle, { fields: f }] of source.cards) {
    if (entier(f.printCount) < Math.max(1, indexMax.get(cle) ?? 0)) trouvees.push(`cards/${cle} : compteur trop petit`);
  }
  return trouvees;
}

/**
 * Nouveaux documents : chemin → { collection, fields, ajouts }.
 * `fields` vient de l'ancien document ; `ajouts` n'est écrit qu'à la création.
 */
export function convertir(source, { organisation, nom, bascule, noms = {} }) {
  const sortie = new Map();
  const org = `orgs/${organisation}`;
  const mettre = (chemin, collection, fields, ajouts = {}) => sortie.set(chemin, { collection, fields, ajouts });
  const fin = (v, jours) => horodatage(date(v) + jours * JOUR);
  // Une carte imprimée il y a plus d'un an serait effacée dès la bascule, et
  // perdrait sa protection : elle est gardée au moins 120 jours de plus.
  const finCarte = (v) => horodatage(Math.max(date(v) + CARTES * JOUR, bascule + JOURNAL * JOUR));

  // Sans offre : aucun nouveau lot n'est possible tant que le super-admin
  // n'a pas ouvert l'organisation, donc après les contrôles.
  mettre(org, 'orgs', {}, { name: chaine(nom), createdAt: horodatage(bascule), updatedAt: horodatage(bascule) });
  for (const [uid, { fields: f }] of source.users) {
    const username = nomMembre(uid, f, noms);
    const { email, ...fiche } = f;
    const supprime = texte(f.status) === 'deleted';
    mettre(`users/${uid}`, 'comptes', { orgId: chaine(organisation) },
      { createdAt: f.createdAt ?? horodatage(bascule) });
    mettre(`${org}/usernames/${username}`, 'usernames', { uid: chaine(uid) });
    mettre(`${org}/members/${uid}`, 'users', { ...fiche, username: chaine(username) }, {
      ...(texte(email) && !supprime && !texte(email).endsWith(FICTIF) ? { email } : {}),
      ...(supprime ? { expireAt: fin(f.updatedAt ?? horodatage(bascule), JOURNAL) } : {}),
    });
  }
  for (const [id, { fields: f }] of source.batches) {
    mettre(`${org}/batches/${id}`, 'batches', f, {
      mismatchCount: { integerValue: '0' }, exportCount: { integerValue: '0' }, exportedKeys: { arrayValue: {} },
      exportedSha256: chaine(''), toReview: { booleanValue: false }, lateReasons: { booleanValue: false },
      approvals: { mapValue: {} }, refusals: { mapValue: {} },
      expireAt: fin(f.createdAt, JOURNAL), cardsExpireAt: finCarte(f.createdAt),
    });
  }
  for (const [id, { fields: f }] of source.cards) {
    mettre(`${org}/cards/${id}`, 'cards', f, { expireAt: finCarte(f.lastPrintedAt) });
  }
  for (const c of ['print_events', 'duplication_events', 'reports', 'activity_feed']) {
    for (const [id, { fields: f }] of source[c]) {
      mettre(`${org}/${c}/${id}`, c, f, { expireAt: fin(f.createdAt ?? f.timestamp, JOURNAL) });
    }
  }
  return sortie;
}

/** Nouveau document ramené aux seuls champs de l'ancienne app. */
export const reduire = (collection, fields) =>
  Object.fromEntries(CHAMPS[collection].filter((k) => k in fields).map((k) => [k, fields[k]]));

/**
 * Comptes Firebase Auth (fichier de `firebase auth:export`) prêts à importer :
 * même uid et même mot de passe, nouvelle adresse de connexion.
 */
export function convertirComptes(exportation, users, { organisation, noms = {} }) {
  const comptes = [];
  const ecartes = [];
  for (const u of exportation.users ?? []) {
    const fiche = users.get(u.localId)?.fields;
    if (!fiche || texte(fiche.status) === 'deleted') {
      ecartes.push(`${u.localId} : ${fiche ? 'compte supprimé' : 'aucune fiche'}`);
      continue;
    }
    const email = u.email?.toLowerCase().endsWith(FICTIF)
      ? `${nomMembre(u.localId, fiche, noms)}@${organisation}${FICTIF.replace('@', '.')}`
      : u.email;
    comptes.push({
      ...u, email, providerUserInfo: (u.providerUserInfo ?? []).filter((p) => p.providerId !== 'password'),
    });
  }
  const connus = new Set((exportation.users ?? []).map((u) => u.localId));
  const sansCompte = [...users].filter(([uid, { fields: f }]) => texte(f.status) !== 'deleted' && !connus.has(uid))
    .map(([uid]) => uid);
  return { fichier: { users: comptes }, ecartes, sansCompte };
}
