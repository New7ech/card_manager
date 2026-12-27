// Migration, retour arrière et sauvegardes. Mode d'emploi : docs/EXPLOITATION.md
// Sans --executer, rien n'est écrit. Sans --reel, seuls l'émulateur local et
// des projets fictifs « demo-… » sont acceptés.
import { readFileSync, writeFileSync } from 'node:fs';
import { parseArgs } from 'node:util';
import { Arret, Base } from './base.mjs';
import { convertirComptes } from './modele.mjs';
import { lireAncien, migrer, retour, verifier } from './operations.mjs';
import { restaurer, sauvegarder } from './sauvegarde.mjs';

const AIDE = `node outils/migration/migration.mjs <commande> [options]

  migrer       --ancien P --nouveau P --organisation id --nom "Nom" [--noms f.json] [--ignorer c]
  verifier     mêmes options que migrer
  retour       --ancien P --nouveau P --organisation id
  comptes      --ancien P --organisation id --fichier export.json --sortie import.json [--noms f.json]
  sauvegarder  --projet P --fichier sauvegarde.cms
  restaurer    --projet P --fichier sauvegarde.cms

  --executer               écrit réellement (sinon : simulation)
  --reel                   vrai projet Google, avec la variable JETON_GOOGLE
  --confirmer P            avec --reel --executer : répéter le projet où l'on écrit`;

const lireJson = (f) => JSON.parse(readFileSync(f, 'utf8').replace(/^\uFEFF/, ''));

async function lancer() {
  const { values: o, positionals: [commande] } = parseArgs({
    allowPositionals: true,
    options: {
      ...Object.fromEntries(['ancien', 'nouveau', 'projet', 'organisation', 'nom', 'noms', 'fichier', 'sortie', 'confirmer']
        .map((k) => [k, { type: 'string' }])),
      ignorer: { type: 'string', multiple: true },
      executer: { type: 'boolean', default: false },
      reel: { type: 'boolean', default: false },
    },
  });
  const exiger = (...noms) => {
    for (const n of noms) if (!o[n]) throw new Arret(`Option --${n} manquante.\n\n${AIDE}`);
  };
  const lecture = (projet) => new Base(projet, { reel: o.reel, lectureSeule: true });
  const ecriture = (projet) => {
    if (o.reel && o.executer && o.confirmer !== projet) {
      throw new Arret(`Cette commande va écrire dans ${projet}. Ajoutez --confirmer ${projet}`);
    }
    return new Base(projet, { reel: o.reel, lectureSeule: !o.executer });
  };
  const noms = o.noms ? lireJson(o.noms) : {};
  const options = { ...o, noms };
  const bilan = (plan) => {
    console.table(plan.bilan);
    console.log(`${plan.ecritures.length} écriture(s) ${o.executer ? 'faites et contrôlées' : 'à faire. SIMULATION : rien n\'est écrit'}.`);
  };
  const montrer = ({ compte, impressions, echantillon }) => {
    console.table(compte);
    console.log(`Total des impressions : ${impressions.ancien} et ${impressions.nouveau}.`);
    console.log('Cartes à comparer à la main (données personnelles : ne pas partager) :');
    console.table(echantillon);
  };

  switch (commande) {
    case 'migrer': {
      exiger('ancien', 'nouveau', 'organisation', 'nom');
      const [ancien, nouveau] = [lecture(o.ancien), ecriture(o.nouveau)];
      bilan(await migrer(ancien, nouveau, options));
      if (o.executer) montrer(await verifier(ancien, nouveau, options));
      break;
    }
    case 'verifier':
      exiger('ancien', 'nouveau', 'organisation', 'nom');
      montrer(await verifier(lecture(o.ancien), lecture(o.nouveau), options));
      break;
    case 'retour': {
      exiger('ancien', 'nouveau', 'organisation');
      const plan = await retour(ecriture(o.ancien), lecture(o.nouveau), options);
      bilan(plan);
      if (plan.comptesARecreer.length) {
        console.log(`Membres arrivés après la bascule, sans connexion dans l'ancien projet : ${plan.comptesARecreer.join(', ')}`);
      }
      break;
    }
    case 'comptes': {
      exiger('ancien', 'organisation', 'fichier', 'sortie');
      const { users } = await lireAncien(lecture(o.ancien), o.ignorer);
      const r = convertirComptes(lireJson(o.fichier), users, options);
      writeFileSync(o.sortie, JSON.stringify(r.fichier), { flag: 'wx', mode: 0o600 });
      console.log(`${r.fichier.users.length} compte(s) à importer.`);
      if (r.ecartes.length) console.log(`Écartés : ${r.ecartes.join(' ; ')}`);
      if (r.sansCompte.length) console.log(`Fiches sans compte de connexion : ${r.sansCompte.join(', ')}`);
      break;
    }
    case 'sauvegarder':
      exiger('projet', 'fichier');
      console.log(`${await sauvegarder(lecture(o.projet), o.fichier, process.env.SAUVEGARDE_MOT_DE_PASSE)} document(s) sauvegardés et relus.`);
      break;
    case 'restaurer': {
      exiger('projet', 'fichier');
      const r = await restaurer(ecriture(o.projet), o.fichier, process.env.SAUVEGARDE_MOT_DE_PASSE, o);
      console.log(`Sauvegarde de ${r.projet} du ${r.date} : ${r.total} document(s), ${r.aEcrire} `
        + (o.executer ? 'écrits et contrôlés.' : 'à écrire. SIMULATION : rien n\'est écrit.'));
      break;
    }
    default:
      throw new Arret(AIDE);
  }
}

try {
  await lancer();
} catch (e) {
  // Les erreurs prévues n'ont pas besoin de trace technique.
  console.error(e instanceof Arret || e.code === 'EEXIST' || e.code?.startsWith?.('ERR_PARSE_ARGS') ? e.message : e);
  process.exitCode = 1;
}
