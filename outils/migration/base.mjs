// Accès administrateur à Firestore par son API REST, sans dépendance.
// Les valeurs gardent leur forme typée ({ timestampValue: … }) : aucune
// précision n'est perdue entre la lecture et l'écriture.
export class Arret extends Error {}

/** Base de production actuelle : jamais une cible de migration ou de restauration. */
export const ANCIENNE_PRODUCTION = 'gestioncarte-8c596';

const pause = (ms) => new Promise((r) => setTimeout(r, ms));

/** Forme indépendante de l'ordre des champs, pour comparer deux valeurs. */
export function canonique(v) {
  if (Array.isArray(v)) return `[${v.map(canonique).join(',')}]`;
  if (v && typeof v === 'object') {
    return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canonique(v[k])}`).join(',')}}`;
  }
  return JSON.stringify(v);
}
export const pareil = (a, b) => canonique(a) === canonique(b);

export class Base {
  #jeton;
  #racine;

  /** `reel` : vrai projet Google ; sinon, émulateur local et projets « demo- ». */
  constructor(projet, { reel = false, lectureSeule = false } = {}) {
    if (!/^[a-z][a-z0-9-]{4,29}$/.test(projet ?? '')) throw new Arret(`Projet invalide : « ${projet} ».`);
    if (!reel && !projet.startsWith('demo-')) {
      throw new Arret(`« ${projet} » n'est pas un projet fictif (demo-…). Un vrai projet exige --reel.`);
    }
    if (reel && projet.startsWith('demo-')) throw new Arret('Un projet demo- n\'existe que dans l\'émulateur.');
    this.#jeton = reel ? process.env.JETON_GOOGLE : 'owner';
    if (!this.#jeton) throw new Arret('Variable JETON_GOOGLE absente (voir docs/EXPLOITATION.md).');
    this.projet = projet;
    this.lectureSeule = lectureSeule;
    this.nom = `projects/${projet}/databases/(default)/documents`;
    this.#racine = `${reel ? 'https://firestore.googleapis.com' : 'http://127.0.0.1:8080'}/v1/${this.nom}`;
  }

  async #appel(suffixe, corps) {
    for (let essai = 1; ; essai++) {
      const r = await fetch(this.#racine + suffixe, {
        method: corps ? 'POST' : 'GET',
        headers: { authorization: `Bearer ${this.#jeton}`, 'content-type': 'application/json' },
        body: corps && JSON.stringify(corps),
      });
      if (r.ok) return r.json();
      const e = (await r.json().catch(() => ({}))).error ?? {};
      if (r.status === 503 && essai < 5) {
        await pause(500 * 2 ** essai);
        continue;
      }
      if (e.status === 'RESOURCE_EXHAUSTED') {
        throw new Arret(`Quota de ${this.projet} atteint. Relancez la même commande demain : elle reprendra.`);
      }
      throw new Arret(`${this.projet} : ${e.status ?? r.status} ${e.message ?? ''}`);
    }
  }

  static #chemin = (p) => p.split('/').map(encodeURIComponent).join('/');

  /** Documents d'une collection : Map(id → { fields, updateTime }). */
  async lister(collection, { absents = false } = {}) {
    const docs = new Map();
    let page = '';
    do {
      const r = await this.#appel(
        `/${Base.#chemin(collection)}?pageSize=300${absents ? '&showMissing=true' : ''}`
        + (page && `&pageToken=${encodeURIComponent(page)}`));
      for (const d of r.documents ?? []) {
        docs.set(d.name.slice(d.name.lastIndexOf('/') + 1),
          { fields: d.fields ?? {}, updateTime: d.updateTime, absent: !d.updateTime });
      }
      page = r.nextPageToken ?? '';
    } while (page);
    return docs;
  }

  /** Collections à la racine, ou sous un document. */
  async collections(document = '') {
    const ids = [];
    let pageToken;
    do {
      const r = await this.#appel(`${document && `/${Base.#chemin(document)}`}:listCollectionIds`, { pageToken });
      ids.push(...(r.collectionIds ?? []));
      pageToken = r.nextPageToken;
    } while (pageToken);
    return ids;
  }

  // Écritures : la condition garantit qu'un document changé entre-temps par
  // quelqu'un d'autre n'est jamais écrasé.
  creer = (chemin, fields) => ({
    update: { name: `${this.nom}/${chemin}`, fields }, currentDocument: { exists: false },
  });
  /** Champs de `masque` absents de `fields` : retirés. Les autres restent. */
  modifier = (chemin, fields, masque, updateTime) => ({
    update: { name: `${this.nom}/${chemin}`, fields },
    updateMask: { fieldPaths: masque },
    currentDocument: { updateTime },
  });
  supprimer = (chemin, updateTime) => ({
    delete: `${this.nom}/${chemin}`, currentDocument: { updateTime },
  });

  async ecrire(ecritures) {
    if (this.lectureSeule) throw new Arret(`${this.projet} est ouvert en lecture seule.`);
    let paquet = [];
    let taille = 0;
    const envoyer = async () => {
      if (paquet.length) await this.#appel(':commit', { writes: paquet });
      paquet = [];
      taille = 0;
    };
    for (const e of ecritures) {
      const n = JSON.stringify(e).length;
      if (paquet.length === 100 || taille + n > 4e6) await envoyer();
      paquet.push(e);
      taille += n;
    }
    await envoyer();
  }
}
