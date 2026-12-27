# Card Manager

Application Flutter interne pour scanner, classer, dédupliquer et imprimer des
cartes physiques, notamment des cartes d'étudiants.

Les fonctionnalités principales sont :

- classement d'images en planche PDF A4, avec détection des doublons ;
- nettoyage des doublons dans un dossier ;
- duplication d'une carte pour impression ;
- lecture OCR de PDF de cartes sur Android ;
- comptes, rôles et statistiques partagées via Firebase ;
- rapports d'audit partagés manuellement par les administrateurs.

## Documentation d'exploitation

Avant une démonstration, une recette ou une mise à jour de l'application,
consulter [le guide de tests et de mise à jour](docs/MISE_A_JOUR_ET_TESTS.md).
Il décrit les données fictives à préparer, les vérifications à réaliser, la
génération d'un APK signé et la diffusion aux utilisateurs.

Migration des données, retour arrière, sauvegardes et plantages :
[guide d'exploitation](docs/EXPLOITATION.md).

Essai complet sur un vrai téléphone avec un projet Firebase de test :
[guide pas à pas](docs/ESSAI_TELEPHONE.md).

## Environnements

L'environnement est choisi à la compilation avec `--dart-define=CARD_ENV=...`.

| Valeur | Base utilisée | Repère |
| --- | --- | --- |
| `emulateur` (par défaut) | Émulateurs locaux, données fictives | Bandeau « EMULATEUR » |
| `test` | Projet Firebase de test, décrit dans `config/test.json` | Bandeau « TEST » |
| `production` | Vraies données | **Fermée** dans cette version |

La production s'ouvrira après la migration des données vers les organisations
([procédure](docs/EXPLOITATION.md)) : d'ici là, `CARD_ENV=production` refuse de démarrer. Une version
`--release` sans environnement est refusée.

## Développer sur l'émulateur

Il faut Java 25, Node.js 22 et la version de Flutter indiquée dans `.fvmrc`.

```powershell
npx firebase-tools@16.0.1 emulators:start --only auth,firestore --project demo-card-manager
```

Dans un second terminal, créer les comptes fictifs (le script affiche leur mot
de passe), puis lancer l'application :

```powershell
node outils/comptes_fictifs.mjs
flutter pub get
flutter run
```

Sur un vrai téléphone Android relié en USB :

```powershell
adb reverse tcp:9099 tcp:9099
adb reverse tcp:8080 tcp:8080
flutter run --dart-define=EMULATOR_HOST=127.0.0.1
```

Dans un navigateur, ouvrir l'application par `http://localhost`, pas par
`127.0.0.1`.

## Organisations

Chaque client a son organisation, isolée des autres. Le super-admin crée
l'organisation et envoie un code d'invitation à son administrateur ; celui-ci
invite ensuite son équipe (panneau admin, onglet « Invitations »). Il n'y a pas
d'inscription libre. Le compte super-admin est désigné hors de l'application,
par un document `platform_admins/{uid}`.

## Offre et suspension

Le super-admin touche une organisation pour régler sa formule, son nombre de
cartes, sa date de fin, ou la suspendre. Sont comptées les cartes sorties en
PDF, une seule fois par lot. Quota atteint ou service suspendu : aucun nouveau
lot, mais les lots commencés se terminent et les données restent accessibles.

## Données personnelles

L'admin d'une organisation règle les durées de conservation, exporte toutes les
données et efface l'historique d'une carte. L'effacement automatique à
l'échéance exige la formule Blaze : voir `docs/MISE_A_JOUR_ET_TESTS.md`.

## Parcours complet

`outils/parcours_organisations.dart` rejoue tout le parcours sur l'émulateur :

```powershell
flutter run -d chrome -t outils/parcours_organisations.dart
```

Limites connues sur le web : en mode debug, le module `pdfx` bloque le démarrage
tant que `pdf.js` n'est pas ajouté à `web/index.html` ; en mode `--profile`, le
module Firebase 6.3.0 ne signale pas l'état de connexion.

## Vérifier

```powershell
flutter analyze --no-fatal-infos
flutter test
npm --prefix firestore_tests ci
npx firebase-tools@16.0.1 emulators:exec --only firestore --project demo-card-manager "npm --prefix firestore_tests test"
```

GitHub Actions relance ces vérifications et compile l'APK de test à chaque
envoi de branche (`.github/workflows/verifications.yml`).

## Compiler et publier

Ne publiez ni application ni règles depuis cette version dans le projet actuel :
ses données n'ont pas encore la structure par organisation. Les corrections
urgentes de l'app en service partent du commit `c2b42a2`. Les commandes de
production reviendront à la bascule.

La version Windows exige Visual Studio avec la charge « Développement Desktop en
C++ » ; copier tout le dossier `build\windows\x64\runner\Release`.
