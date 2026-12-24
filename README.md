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

## Environnements

L'environnement est choisi à la compilation avec `--dart-define=CARD_ENV=...`.

| Valeur | Base utilisée | Repère |
| --- | --- | --- |
| `emulateur` (par défaut) | Émulateurs locaux, données fictives | Bandeau « EMULATEUR » |
| `test` | Projet Firebase de test, décrit dans `config/test.json` | Bandeau « TEST » |
| `production` | Vraies données | Aucun bandeau |

La production n'est jamais utilisée sans option explicite, et une version
`--release` sans environnement est refusée.

## Développer sur l'émulateur

Il faut Java 21, Node.js 22 et la version de Flutter indiquée dans `.fvmrc`.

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
demande de fusion (`.github/workflows/verifications.yml`).

## Compiler pour la production

```powershell
flutter build apk --release --dart-define=CARD_ENV=production
flutter build web --release --dart-define=CARD_ENV=production
flutter build windows --release --dart-define=CARD_ENV=production
```

La version Windows exige Visual Studio avec la charge « Développement Desktop en
C++ » ; copier tout le dossier `build\windows\x64\runner\Release`.

Publier exige aussi de nommer la production (`-P production`) :

```powershell
firebase deploy -P production --only firestore:rules,firestore:indexes
firebase deploy -P production --only hosting
```
