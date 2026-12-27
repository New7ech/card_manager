// Sauvegarde complète d'un projet dans un fichier chiffré, et restauration
// dans un projet vide. Les comptes de connexion (Firebase Auth) n'y sont pas.
import { createCipheriv, createDecipheriv, randomBytes, scryptSync } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { gunzipSync, gzipSync } from 'node:zlib';
import { ANCIENNE_PRODUCTION, Arret, pareil } from './base.mjs';

const ENTETE = Buffer.from('CARDMANAGER-SAUVEGARDE-1\n');

function cle(motDePasse, sel) {
  if ((motDePasse ?? '').length < 12) {
    throw new Arret('Variable SAUVEGARDE_MOT_DE_PASSE absente ou trop courte (12 caractères au moins).');
  }
  return scryptSync(motDePasse, sel, 32);
}

/** Tous les documents : chemin → champs. Seul `orgs` a des sous-collections. */
export async function toutLire(base) {
  const docs = {};
  const lire = async (collection) => {
    for (const [id, d] of await base.lister(collection, { absents: collection === 'orgs' })) {
      const chemin = `${collection}/${id}`;
      if (!d.absent) docs[chemin] = d.fields;
      if (collection === 'orgs') {
        for (const c of await base.collections(chemin)) await lire(`${chemin}/${c}`);
      }
    }
  };
  for (const c of await base.collections()) await lire(c);
  return docs;
}

export async function sauvegarder(base, fichier, motDePasse) {
  const sel = randomBytes(16);
  const secret = cle(motDePasse, sel);
  const docs = await toutLire(base);
  const nombre = Object.keys(docs).length;
  if (!nombre) throw new Arret(`${base.projet} est vide : aucune sauvegarde écrite.`);
  const iv = randomBytes(12);
  const chiffre = createCipheriv('aes-256-gcm', secret, iv);
  const contenu = gzipSync(JSON.stringify({ projet: base.projet, date: new Date().toISOString(), docs }));
  const corps = Buffer.concat([chiffre.update(contenu), chiffre.final()]);
  // « wx » : ne remplace jamais une sauvegarde existante.
  writeFileSync(fichier, Buffer.concat([ENTETE, sel, iv, chiffre.getAuthTag(), corps]), { flag: 'wx' });
  lireSauvegarde(fichier, motDePasse); // Relue tout de suite : un fichier abîmé se voit maintenant.
  return nombre;
}

export function lireSauvegarde(fichier, motDePasse) {
  const b = readFileSync(fichier);
  if (!b.subarray(0, ENTETE.length).equals(ENTETE)) throw new Arret('Ce fichier n\'est pas une sauvegarde.');
  let n = ENTETE.length;
  const prendre = (taille) => b.subarray(n, (n += taille));
  const secret = cle(motDePasse, prendre(16));
  const dechiffre = createDecipheriv('aes-256-gcm', secret, prendre(12));
  dechiffre.setAuthTag(prendre(16));
  try {
    return JSON.parse(gunzipSync(Buffer.concat([dechiffre.update(b.subarray(n)), dechiffre.final()])));
  } catch {
    throw new Arret('Mot de passe incorrect ou fichier abîmé.');
  }
}

export async function restaurer(base, fichier, motDePasse, { executer = false } = {}) {
  if (base.projet === ANCIENNE_PRODUCTION) throw new Arret('L\'ancienne production ne peut pas être une cible.');
  const { projet, date, docs } = lireSauvegarde(fichier, motDePasse);
  const chemins = Object.keys(docs);
  const present = await toutLire(base);
  // Reprise après une coupure : seuls des documents identiques sont acceptés.
  const etrangers = Object.keys(present).filter((c) => !docs[c] || !pareil(docs[c], present[c]));
  if (etrangers.length) throw new Arret(`${base.projet} contient déjà d'autres données : restaurez dans un projet vide.`);
  const manquants = chemins.filter((c) => !present[c]);
  if (executer) {
    await base.ecrire(manquants.map((c) => base.creer(c, docs[c])));
    if (!pareil(await toutLire(base), docs)) throw new Arret('Contrôle : la base restaurée diffère de la sauvegarde.');
  }
  return { projet, date, total: chemins.length, aEcrire: manquants.length };
}
