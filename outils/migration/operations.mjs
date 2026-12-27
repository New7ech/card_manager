// Migration et retour arrière. Chaque opération calcule d'abord un plan, sans
// rien écrire ; relancée après exécution, son plan est vide.
import { Arret, ANCIENNE_PRODUCTION, pareil } from './base.mjs';
import {
  ANCIEN, CHAMPS, DATE, MEMBRE, JOURNAL, anomalies, convertir, date, empreinte, entier, liste, reduire, texte,
} from './modele.mjs';

const JOURNAUX = ['print_events', 'duplication_events', 'reports', 'activity_feed'];
const lister = (titre, lignes) => {
  const reste = lignes.length - 50;
  return `${titre}\n${lignes.slice(0, 50).map((l) => `  - ${l}`).join('\n')}${reste > 0 ? `\n  … et ${reste} autres` : ''}`;
};
const perime = (f) => date(f.createdAt ?? f.timestamp) + JOURNAL * 864e5 < Date.now();

export async function lireAncien(base, ignorer = []) {
  const racines = await base.collections();
  const inconnues = racines.filter((c) => !(c in ANCIEN) && !ignorer.includes(c));
  if (inconnues.length) {
    throw new Arret(lister(`Collections inconnues dans ${base.projet} (à examiner, puis --ignorer nom) :`, inconnues));
  }
  const docs = {};
  for (const c of Object.keys(ANCIEN)) docs[c] = await base.lister(c);
  return docs;
}

export async function lireNouveau(base, organisation) {
  const org = `orgs/${organisation}`;
  const docs = { comptes: await base.lister('users'), usernames: await base.lister(`${org}/usernames`) };
  docs.users = await base.lister(`${org}/members`);
  for (const c of ['batches', 'cards', ...JOURNAUX]) docs[c] = await base.lister(`${org}/${c}`);
  docs.orgs = await base.lister('orgs');
  docs.marque = (await base.lister('migrations')).get(organisation);
  // Cartes effacées à la demande d'une personne : empreinte → date.
  docs.effacees = new Map();
  for (const { fields: f } of docs.activity_feed.values()) {
    if (texte(f.action) === 'Effacement Carte') {
      docs.effacees.set(texte(f.refId), Math.max(date(f.timestamp), docs.effacees.get(texte(f.refId)) ?? 0));
    }
  }
  return docs;
}

const choisir = (fields, champs) => Object.fromEntries(champs.filter((k) => k in fields).map((k) => [k, fields[k]]));
const absentsDe = (a, b) => [...a.print_events].filter(([id, d]) => !b.print_events.has(id) && !perime(d.fields)).map(([id]) => id);
const effaceeApres = (nouveau, cle, f) => (nouveau.effacees.get(empreinte(cle)) ?? 0) > date(f.lastPrintedAt);
const unir = (a, b) => [...new Set([...liste(a), ...liste(b)])].sort();
const enListe = (ids) => ({ arrayValue: { values: ids.map((s) => ({ stringValue: s })) } });

class Plan {
  ecritures = [];
  bilan = {};
  noter(collection, quoi, ecriture) {
    this.bilan[collection] ??= { creer: 0, modifier: 0, supprimer: 0, identiques: 0 };
    this.bilan[collection][quoi]++;
    if (ecriture) this.ecritures.push(ecriture);
  }
}

/** Ancien projet → organisation du nouveau. */
export async function planMigration(source, cible, options) {
  const { organisation, nom, noms = {}, ignorer } = options;
  if (cible.projet === ANCIENNE_PRODUCTION) throw new Arret('L\'ancienne production ne peut pas être une cible.');
  if (source.projet === cible.projet) throw new Arret('Source et cible sont le même projet.');
  if (!/^[a-z0-9][a-z0-9-]{1,28}[a-z0-9]$/.test(organisation ?? '')) throw new Arret('Identifiant d\'organisation invalide.');
  if (!nom?.trim() || nom.length > 120) throw new Arret('Nom d\'organisation absent ou trop long.');

  const ancien = await lireAncien(source, ignorer);
  const defauts = anomalies(ancien, noms);
  if (defauts.length) throw new Arret(lister(`${defauts.length} anomalie(s) dans ${source.projet}, rien n'est écrit :`, defauts));

  const nouveau = await lireNouveau(cible, organisation);
  const marque = nouveau.marque?.fields;
  if (!marque && nouveau.orgs.has(organisation)) throw new Arret(`${organisation} existe déjà et ne vient pas d'une migration.`);
  if (marque && texte(marque.source) !== source.projet) throw new Arret(`${organisation} vient d'un autre projet.`);
  const aRejouer = absentsDe(nouveau, ancien);
  if (aRejouer.length) {
    throw new Arret(`${aRejouer.length} impression(s) du nouveau projet manquent dans l'ancien : lancez d'abord « retour ».`);
  }

  const bascule = marque ? date(marque.startedAt) : Date.now();
  const plan = new Plan();
  const recents = [];
  const conflits = [];
  for (const [chemin, { collection, fields, ajouts }] of convertir(ancien, { organisation, nom, bascule, noms })) {
    const id = chemin.slice(chemin.lastIndexOf('/') + 1);
    const present = nouveau[collection].get(id);
    if (!present) {
      if (collection === 'cards' && effaceeApres(nouveau, id, fields)) recents.push(chemin);
      // Déjà effacé à l'échéance par Firestore : ne pas le faire revenir.
      else if (marque?.finishedAt && JOURNAUX.includes(collection) && perime(fields)) plan.noter(collection, 'identiques');
      else plan.noter(collection, 'creer', cible.creer(chemin, { ...ajouts, ...fields }));
      continue;
    }
    const suivis = collection === 'users' ? MEMBRE : CHAMPS[collection] ?? Object.keys(fields);
    const voulu = choisir(fields, suivis);
    if (pareil(voulu, choisir(present.fields, suivis))) {
      plan.noter(collection, 'identiques');
    } else if (DATE[collection]) {
      const d = DATE[collection];
      if (date(present.fields[d]) > date(fields[d])) {
        recents.push(chemin);
        continue;
      }
      const carte = collection === 'cards';
      plan.noter(collection, 'modifier', cible.modifier(chemin, carte ? { ...voulu, ...ajouts } : voulu,
        carte ? [...suivis, 'expireAt'] : suivis, present.updateTime));
    } else if (collection === 'reports') {
      const vus = unir(fields.seenBy, present.fields.seenBy);
      if (vus.length === liste(present.fields.seenBy).length) plan.noter(collection, 'identiques');
      else plan.noter(collection, 'modifier', cible.modifier(chemin, { seenBy: enListe(vus) }, ['seenBy'], present.updateTime));
    } else conflits.push(chemin);
  }
  if (conflits.length) throw new Arret(lister('Documents différents dans le nouveau projet, rien n\'est écrit :', conflits));
  if (recents.length) {
    throw new Arret(lister('Documents plus récents dans le nouveau projet : lancez d\'abord « retour ».', recents));
  }
  return { ...plan, marque: nouveau.marque, bascule, ancien, nouveau };
}

export async function migrer(source, cible, options) {
  const plan = await planMigration(source, cible, options);
  if (!options.executer) return plan;
  const chemin = `migrations/${options.organisation}`;
  if (!plan.marque) {
    await cible.ecrire([cible.creer(chemin, {
      source: { stringValue: source.projet },
      startedAt: { timestampValue: new Date(plan.bascule).toISOString() },
    })]);
  }
  await cible.ecrire(plan.ecritures);
  await verifier(source, cible, options);
  const { updateTime } = (await cible.lister('migrations')).get(options.organisation);
  await cible.ecrire([cible.modifier(chemin,
    { finishedAt: { timestampValue: new Date().toISOString() } }, ['finishedAt'], updateTime)]);
  return plan;
}

/** Relit les deux projets et compare tout. Lève [Arret] au premier écart. */
export async function verifier(source, cible, options) {
  const { ecritures, ancien, nouveau } = await planMigration(source, cible, options);
  if (ecritures.length) throw new Arret(`Contrôle : ${ecritures.length} écart(s) entre les deux projets.`);
  const compte = {};
  for (const c of Object.keys(ANCIEN)) {
    compte[c] = { ancien: ancien[c].size, nouveau: [...ancien[c].keys()].filter((id) => nouveau[c].has(id)).length };
  }
  const somme = (docs) => [...ancien.cards.keys()].reduce((n, id) => n + entier(docs.cards.get(id)?.fields.printCount), 0);
  const impressions = { ancien: somme(ancien), nouveau: somme(nouveau) };
  if (impressions.ancien !== impressions.nouveau) throw new Arret('Contrôle : total des impressions différent.');
  const orphelins = [...nouveau.batches.values()].filter(({ fields: f }) => !nouveau.users.has(texte(f.ownerUid)));
  if (orphelins.length) throw new Arret(`Contrôle : ${orphelins.length} lot(s) sans propriétaire.`);
  // Cartes à comparer à la main, réparties dans tout l'historique.
  const cles = [...ancien.cards.keys()].sort();
  const pas = Math.max(1, Math.floor(cles.length / 20));
  const echantillon = cles.filter((_, i) => i % pas === 0).slice(0, 20).map((cle) => {
    const f = nouveau.cards.get(cle)?.fields ?? {};
    return { carte: cle, impressions: entier(f.printCount), derniere: f.lastPrintedAt?.timestampValue };
  });
  return { compte, impressions, echantillon };
}

/**
 * Retour arrière : rejoue dans l'ancien projet tout ce qui s'est passé dans le
 * nouveau, pour qu'aucune carte imprimée depuis la bascule ne soit oubliée.
 */
export async function planRetour(ancienneBase, nouvelleBase, { organisation, ignorer }) {
  const nouveau = await lireNouveau(nouvelleBase, organisation);
  if (texte(nouveau.marque?.fields.source) !== ancienneBase.projet) {
    throw new Arret(`${organisation} n'a pas été migrée depuis ${ancienneBase.projet}.`);
  }
  if (!nouveau.marque.fields.finishedAt) throw new Arret('La migration n\'est pas terminée : rien à rejouer.');
  const ancien = await lireAncien(ancienneBase, ignorer);
  const divergents = absentsDe(ancien, nouveau);
  if (divergents.length) {
    throw new Arret(lister('L\'ancien projet a imprimé après la bascule (il devait être en lecture seule). '
      + 'À examiner avant tout retour :', divergents));
  }
  const plan = new Plan();
  const comptesARecreer = [];
  const cree = (c, id, f) => plan.noter(c, 'creer', ancienneBase.creer(`${c}/${id}`, reduire(c, f)));
  for (const c of ['users', 'batches', 'cards']) {
    for (const [id, { fields: f }] of nouveau[c]) {
      const present = ancien[c].get(id);
      if (!present) {
        if (c === 'users') comptesARecreer.push(texte(f.username));
        cree(c, id, f);
        continue;
      }
      const suivis = c === 'users' ? [...MEMBRE] : CHAMPS[c];
      // Un membre supprimé ne garde pas son email dans l'ancien projet.
      if (c === 'users' && texte(f.status) === 'deleted' && 'email' in present.fields) suivis.push('email');
      const voulu = choisir(reduire(c, f), suivis);
      if (pareil(voulu, choisir(present.fields, suivis)) || date(present.fields[DATE[c]]) > date(f[DATE[c]])) {
        plan.noter(c, 'identiques');
      } else plan.noter(c, 'modifier', ancienneBase.modifier(`${c}/${id}`, voulu, suivis, present.updateTime));
    }
  }
  for (const [cle, { fields: f, updateTime }] of ancien.cards) {
    if (!nouveau.cards.has(cle) && effaceeApres(nouveau, cle, f)) {
      plan.noter('cards', 'supprimer', ancienneBase.supprimer(`cards/${cle}`, updateTime));
    }
  }
  for (const c of JOURNAUX) {
    for (const [id, { fields: f }] of nouveau[c]) {
      const present = ancien[c].get(id);
      if (!present) {
        if (!perime(f)) cree(c, id, f);
        continue;
      }
      const vus = c === 'reports' ? unir(f.seenBy, present.fields.seenBy) : [];
      if (vus.length > liste(present.fields.seenBy).length) {
        plan.noter(c, 'modifier', ancienneBase.modifier(`${c}/${id}`, { seenBy: enListe(vus) }, ['seenBy'], present.updateTime));
      } else plan.noter(c, 'identiques');
    }
  }
  return { ...plan, comptesARecreer };
}

export async function retour(ancienneBase, nouvelleBase, options) {
  const plan = await planRetour(ancienneBase, nouvelleBase, options);
  if (!options.executer) return plan;
  await ancienneBase.ecrire(plan.ecritures);
  const reste = (await planRetour(ancienneBase, nouvelleBase, options)).ecritures.length;
  if (reste) throw new Arret(`Contrôle : ${reste} écart(s) après le retour. Relancez la commande.`);
  return plan;
}
