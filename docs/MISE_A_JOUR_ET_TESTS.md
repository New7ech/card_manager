# Guide de tests et de mise à jour

Ce guide permet de préparer une démonstration, tester une version et diffuser
une mise à jour de Card Manager sans oublier les étapes importantes.

## Règle essentielle : pas de données réelles pendant les tests

Ne jamais utiliser de vraies cartes d'étudiants, de vraies photos, de vrais
noms ou des identifiants de production dans une démonstration ou une recette.
Les tests doivent utiliser uniquement des données fictives et un environnement
Firebase de test lorsque cela est possible.

Créer localement un dossier `test_data` (il ne doit pas forcément être ajouté à
Git) avec :

- entre 5 et 10 images de cartes fictives lisibles ;
- deux copies strictement identiques d'une image, pour le test de déduplication ;
- un PDF propre contenant plusieurs cartes fictives, pour le test OCR ;
- un PDF flou, penché ou partiellement lisible, pour vérifier les cas d'échec ;
- éventuellement une image dans un format différent pris en charge par
  l'application, par exemple PNG ou WEBP.

Exemples de noms fictifs : **Amina Diallo**, **Jean Martin**, **Fatou Ndiaye**
et **Sara Benali**. Ces noms ne doivent correspondre à aucune personne réelle
de l'établissement.

Créer également au minimum trois comptes de test : un administrateur et deux
utilisateurs standards. Ne jamais diffuser leurs mots de passe.

> **Production fermée dans cette version** : les données doivent d'abord être
> migrées vers les organisations ([procédure](EXPLOITATION.md)). Les commandes de production
> ci-dessous ne s'appliquent qu'après cette migration.

## Environnements Firebase

Pour éviter tout risque sur les vrais comptes, séparer les environnements :

| `CARD_ENV` | Usage | Données autorisées |
| --- | --- | --- |
| `emulateur` (par défaut) | Développement et essais, sans connexion à un vrai projet | Fictives uniquement |
| `test` | Essais sur téléphone et démonstrations | Fictives uniquement |
| `production` | Application réellement utilisée | Comptes réels et statistiques de production |

Un bandeau affiche l'environnement hors production. Sur Android, les versions
`emulateur` et `test` sont des applications distinctes, installables à côté de
la vraie. Ne pas remettre `android/app/google-services.json` : ce fichier
imposerait un projet Firebase quel que soit l'environnement demandé.

Pour l'environnement `test`, créer un projet Firebase séparé, y activer la
connexion par email, publier les règles, puis :

1. copier `config/test.exemple.json` en `config/test.json` (ignoré par Git) ;
2. y reporter la configuration de l'application du projet de test ;
3. lancer `flutter run --dart-define-from-file=config/test.json`.

## Vérifications avant une livraison

Exécuter ces commandes depuis la racine du projet :

```powershell
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release --dart-define=CARD_ENV=production
```

Les parcours ci-dessous créent des données : les vérifier avec une version
`test`, jamais avec l'APK de production. Installer cette version sur au moins un téléphone Android et
vérifier manuellement :

- l'arrivée avec un code d'invitation, la connexion par nom ou email, le mot de
  passe oublié et la déconnexion ;
- le classement de plusieurs cartes et l'ouverture du PDF A4 généré ;
- la détection et le déplacement des doublons ;
- la duplication d'une carte de visite avec un motif, et son refus pour une carte
  d'étudiant déjà passée dans un lot ou dont l'identifiant est lu (Android) ;
- l'annulation d'un lot après « Enregistrer » : motif exigé, lot visible dans
  l'onglet admin « Contrôle » ;
- une réimpression quand l'approbation est activée : PDF bloqué, puis approuvée
  par un autre admin ;
- un numéro saisi différent du numéro lu : alerte sur la carte ;
- la lecture OCR d'un PDF lisible et le signalement des cartes non reconnues ;
- l'affichage des statistiques dans le panneau administrateur ;
- le blocage d'un compte de test et sa déconnexion automatique ;
- l'onglet admin « Données » : changement des durées, export du fichier JSON ;
- l'effacement d'une carte depuis « Historique », avec motif ;
- « Supprimer mon compte » avec un compte non admin ;
- la déconnexion puis la connexion d'un autre compte, sans redémarrer l'app ;
- après confirmation d'un lot, « Enregistrer une copie » n'est plus proposé ;
- le bandeau d'offre : alerte à 80 %, quota atteint, organisation suspendue ;
- un lot commencé avant la suspension peut être sorti puis confirmé.

Une version ne doit pas être distribuée si une régression bloque l'un de ces
parcours principaux.

## Effacement automatique des données

Chaque enregistrement porte sa date de fin, mais c'est Firestore qui l'efface.
Cela exige la formule payante **Blaze** et le déploiement des index :

```powershell
npx firebase-tools@16.0.1 deploy --only firestore:indexes --project <projet-de-test>
```

Vérifier ensuite dans la console Firebase (Firestore, « Time-to-live ») que les
dix collections sont actives sur le champ `expireAt`. Firestore efface en
général dans les 24 heures après l'échéance, pas à la minute près. L'émulateur
n'exécute pas cet effacement : l'essayer sur le projet de test, jamais sur
`gestioncarte-8c596`.

## Index et lectures

Déployer aussi les index (commande ci-dessus) avant l'application : sans eux,
« Mes lots en cours » et le tableau de bord ne se chargent pas. L'émulateur ne
signale pas un index manquant.

Pour mesurer les lectures d'une journée type sur l'émulateur :

```powershell
npx firebase-tools@16.0.1 emulators:exec --only firestore --project demo-card-manager "node firestore_tests/mesure_lectures.js"
```

## Numéro de version

Avant chaque mise à jour, modifier le champ `version` dans `pubspec.yaml`.

```yaml
version: 1.0.0+1
```

Exemple après une correction :

```yaml
version: 1.0.1+2
```

Le premier nombre (`1.0.1`) est la version visible par les utilisateurs. Le
nombre situé après `+` est le numéro technique Android : il doit être augmenté
à chaque diffusion, sinon Android refusera l'installation comme mise à jour.

## Signature Android : à ne jamais perdre

Une APK de production doit être signée avec la même clé à chaque publication.
Cette clé permet à Android de reconnaître qu'une nouvelle APK est bien une mise
à jour de l'application existante.

Le projet lit les informations de signature depuis `android/key.properties`.
Ce fichier et les fichiers de clé sont déjà exclus de Git : ils ne doivent
jamais être commités, envoyés dans un groupe ou placés dans un dépôt public.

À créer une seule fois, puis à sauvegarder dans un emplacement chiffré et
réservé au propriétaire :

```powershell
keytool -genkeypair -v -keystore card_manager_release.keystore -alias cardmanager -keyalg RSA -keysize 2048 -validity 10000
```

Créer ensuite `android/key.properties` avec les valeurs correspondant à cette
clé, sans les publier :

```properties
storePassword=VOTRE_MOT_DE_PASSE
keyPassword=VOTRE_MOT_DE_PASSE
keyAlias=cardmanager
storeFile=../card_manager_release.keystore
```

> La perte de la clé ou de ses mots de passe peut empêcher la publication de
> futures mises à jour de l'application déjà installée. Conserver une copie de
> secours hors du dépôt, par exemple dans un gestionnaire de mots de passe et
> un coffre-fort chiffré.

## Diffuser une mise à jour par APK

Pour une diffusion interne, générer l'APK :

```powershell
flutter build apk --release --dart-define=CARD_ENV=production
```

Le fichier est normalement créé ici :

```text
build\app\outputs\flutter-apk\app-release.apk
```

Avant de l'envoyer aux utilisateurs :

1. Vérifier que le numéro de version a augmenté.
2. Installer l'APK sur le téléphone du propriétaire et refaire les tests
   essentiels.
3. Renommer le fichier avec la version, par exemple
   `card-manager-1.0.1.apk`.
4. Déposer l'APK dans un emplacement interne maîtrisé, comme Google Drive,
   SharePoint ou un canal Telegram interne.
5. Communiquer le lien, la version, les nouveautés et la date limite de mise à
   jour aux utilisateurs.

Si l'APK utilise le même identifiant d'application, la même clé de signature et
un numéro technique supérieur, Android l'installe par-dessus la version
existante. Les données locales sont normalement conservées sur le même
téléphone ; les PDF et journaux importants doivent néanmoins être sauvegardés
avant une mise à jour importante.

Cette distribution par APK ne prévient pas automatiquement les utilisateurs.
Il faut donc leur transmettre l'information et le lien de téléchargement.

## Évolution vers le Google Play Store

Pour gérer des mises à jour plus facilement, une publication ultérieure sur le
Google Play Store est recommandée. Le fichier à préparer est alors un App
Bundle :

```powershell
flutter build appbundle --release --dart-define=CARD_ENV=production
```

Le fichier généré est généralement :

```text
build\app\outputs\bundle\release\app-release.aab
```

Procédure conseillée :

1. Créer le compte développeur Google Play du propriétaire.
2. Créer la fiche de l'application dans la Play Console.
3. Publier d'abord la version dans le canal de **test interne**.
4. Ajouter quelques testeurs et recueillir leurs retours.
5. Corriger les problèmes éventuels, puis publier en production.

Le Play Store peut alors proposer les mises à jour aux utilisateurs et simplifie
la gestion des versions. La même clé de signature doit toujours être protégée.

## Données et mises à jour en temps réel

Les comptes, rôles, statuts et statistiques partagées sont stockés dans
Firestore. Les modifications réalisées depuis le panneau administrateur sont
visibles en temps réel : par exemple, un utilisateur bloqué est déconnecté par
l'application.

Les PDF générés et le journal détaillé restent principalement sur l'appareil.
Ils ne constituent pas une sauvegarde centralisée : en cas de changement de
téléphone ou de désinstallation, exporter les fichiers importants au préalable.

## Journal de livraison

Après chaque publication, compléter ce tableau dans cette page ou dans un
outil de suivi interne :

| Version | Date | Changements principaux | Testé par | Diffusion |
| --- | --- | --- | --- | --- |
| 1.0.0+1 | À compléter | Première version | À compléter | À compléter |
