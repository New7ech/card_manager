# Essai sur téléphone avec un projet Firebase de test

But : faire le parcours complet sur un vrai téléphone Android, avec **deux
organisations fictives**, avant tout pilote.

Trois règles pendant tout l'essai :

- cartes, noms et numéros **inventés** ; votre propre adresse email suffit ;
- jamais le projet `gestioncarte-8c596` ;
- ne partagez ni mot de passe, ni `config/test.json`, ni capture de la console.

Les menus de la console Firebase changent parfois de nom. Si une étape ne
ressemble pas à votre écran, arrêtez-vous et notez-la.

## Partie 1 : préparer l'ordinateur

Une seule fois. Ce poste a Android Studio, mais **pas encore le SDK Android**.

**1.1** Mettre Flutter à la version du projet. Cela change Flutter pour tous vos
projets ; la version 3.50.3 actuelle ne peut pas compiler cet APK.

```powershell
git -C C:\src\flutter checkout 3.41.9
```

Pour y revenir plus tard : `git -C C:\src\flutter checkout stable`.

**1.2** Ouvrir Android Studio, puis **More Actions > SDK Manager**.

- Emplacement du SDK : choisir `C:\Android\Sdk`. L'emplacement proposé contient
  un espace (« Professeur tech »), ce qui peut gêner certains outils : simple
  précaution.
- Onglet **SDK Platforms** : cocher l'API **36**.
- Onglet **SDK Tools** : cocher Android SDK Build-Tools, Android SDK Command-line
  Tools, Android SDK Platform-Tools, CMake et NDK (Side by side).
- Cliquer sur **Apply**. Le téléchargement est volumineux.

**1.3** Indiquer cet emplacement à Flutter :

```powershell
flutter config --android-sdk C:\Android\Sdk
```

Lire puis accepter les licences :

```powershell
flutter doctor --android-licenses
```

Contrôler. La ligne « Android toolchain » doit être cochée :

```powershell
flutter doctor
```

**1.4** Sur le téléphone : **Paramètres > À propos du téléphone**, toucher sept
fois **Numéro de build**, puis activer **Débogage USB** dans **Options pour les
développeurs**. Les noms varient selon la marque. Brancher le câble et accepter
l'autorisation affichée. Le téléphone doit apparaître ici :

```powershell
flutter devices
```

S'il n'apparaît pas : changer de câble, choisir « Transfert de fichiers » sur le
téléphone, ou installer le pilote USB de la marque.

## Partie 2 : créer le projet Firebase de test

Dans la [console Firebase](https://console.firebase.google.com). La formule
gratuite Spark suffit et ne demande pas de moyen de paiement.

**2.1 Projet.** Créer un projet, par exemple `cartes-essai`. Google Analytics :
non. Noter l'**identifiant du projet** (il peut finir par des chiffres).

**2.2 Application Android.** Ajouter une application, icône Android :

- nom du package, exactement : `com.cardmanager.card_manager.test`
- ne pas encore télécharger le fichier proposé ; passer les étapes suivantes.

**2.3 Connexion.** Authentication > **Sign-in method** : activer **Email/Password**
(sans « Email link »), puis **Google**.

**2.4 Base.** Firestore > **Create database**, édition **Standard** si elle est
demandée, base `(default)`, mode **production**. La région est définitive pour ce
projet, mais n'engage pas celle de la vraie production.

**2.5 Empreinte pour la connexion Google.** Compiler une première fois crée la clé
de débogage de ce poste. Depuis le dossier du projet, sur la branche
`lot-1g-migration` :

```powershell
Set-Location C:\Techne\card_manager
```

```powershell
git switch lot-1g-migration
```

```powershell
flutter build apk --debug
```

La première compilation est longue. Afficher ensuite l'empreinte :

```powershell
& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -list -v -keystore "$HOME\.android\debug.keystore" -alias androiddebugkey -storepass android | Select-String "SHA1:"
```

Dans Firebase, **Paramètres du projet > Général > Vos applications**, ajouter ce
SHA-1 dans « Empreintes de certificat SHA », puis télécharger
`google-services.json`. Le laisser dans **Téléchargements** : ne jamais le copier
dans `android\app`, il imposerait un projet fixe.

**2.6 Configuration de l'app.** Cette commande crée `config\test.json` (ignoré par
Git) à partir du fichier téléchargé :

```powershell
$g = Get-Content "$HOME\Downloads\google-services.json" -Raw | ConvertFrom-Json
$c = $g.client | Where-Object { $_.client_info.android_client_info.package_name -eq 'com.cardmanager.card_manager.test' }
[ordered]@{
  CARD_ENV = 'test'
  FIREBASE_PROJECT_ID = $g.project_info.project_id
  FIREBASE_API_KEY = $c.api_key[0].current_key
  FIREBASE_APP_ID = $c.client_info.mobilesdk_app_id
  FIREBASE_SENDER_ID = $g.project_info.project_number
  FIREBASE_AUTH_DOMAIN = "$($g.project_info.project_id).firebaseapp.com"
  GOOGLE_SERVER_CLIENT_ID = "$(($c.oauth_client | Where-Object client_type -eq 3 | Select-Object -First 1).client_id)"
} | ConvertTo-Json | Set-Content config\test.json
Get-Content config\test.json
```

Les sept valeurs doivent être remplies et le projet doit être **celui de test**.
Si `GOOGLE_SERVER_CLIENT_ID` est vide, Google n'était pas encore activé :
retélécharger le fichier et recommencer.

**2.7 Règles et index.** Remplacer `<projet-de-test>` par votre identifiant, et
relire la commande avant de la lancer :

```powershell
npx firebase-tools@16.0.1 login
```

```powershell
npx firebase-tools@16.0.1 deploy --only "firestore:rules,firestore:indexes" --project <projet-de-test>
```

L'effacement automatique (« TTL ») peut être refusé sans facturation : la
documentation n'est pas claire. Si l'erreur parle de TTL ou de « billing »,
publier les index sans lui :

```powershell
New-Item -ItemType Directory -Force build\essai | Out-Null
Copy-Item firestore.rules build\essai\
$i = Get-Content firestore.indexes.json -Raw | ConvertFrom-Json
$i.fieldOverrides = @()
$i | ConvertTo-Json -Depth 20 | Set-Content build\essai\firestore.indexes.json
'{"firestore":{"rules":"firestore.rules","indexes":"firestore.indexes.json"}}' | Set-Content build\essai\firebase.json
```

```powershell
npx firebase-tools@16.0.1 deploy --config build\essai\firebase.json --only "firestore:rules,firestore:indexes" --project <projet-de-test>
```

Dans Firestore > **Index**, attendre que tous soient « Activé ».

**2.8 Super-admin.** Authentication > **Users** > **Add user** : une adresse et un
mot de passe choisis par vous. Copier l'**UID** affiché. Puis, dans Firestore >
**Data**, créer la collection `platform_admins` avec un document :

- identifiant du document : l'UID copié ;
- un champ `note`, texte, valeur `essai`.

## Partie 3 : préparer des cartes fictives

Dans Word ou un autre outil, créer **8 cartes** différentes, puis en faire des
images et les copier sur le téléphone. Texte de la première :

```text
UNIVERSITE THOMAS SANKARA
CARTE D'ETUDIANT 2026-2027
Nom : EXEMPLE
Prenom : UN
INE : N00000000001
```

Changer le prénom et le dernier chiffre de l'INE pour chaque carte : `N` suivi de
11 chiffres. Écrire « SPÉCIMEN » en travers, sans couvrir le texte. Ajouter :

- une **copie exacte** du fichier de la carte 1 ;
- une carte de visite inventée, sans INE ;
- un PDF contenant les cartes 1 à 4.

## Partie 4 : installer l'app

```powershell
flutter run --dart-define-from-file=config/test.json
```

L'app « Cartes TEST » s'installe à côté de la vraie, avec un bandeau **TEST**.

**Arrêtez tout si le bandeau n'affiche pas TEST.**

Une fois installée, elle s'ouvre sans câble. Une version de débogage est plus
lente que la version finale : ne jugez pas la vitesse.

## Partie 5 : le parcours

Noter **OK** ou **KO** pour chaque ligne. En cas de KO, noter le message exact et
continuer si possible.

Comptes : A est `imprimerie-essai`, B est `ecole-essai`. Dans A, créer `admin.a`,
`admin.deux`, `operateur.a` et `visite.a`. Dans B, `admin.b`. Deux admins sont
nécessaires dans A, car aucun ne peut approuver ses propres lots.

Certains textes de l'app sont encore écrits sans accents. Si l'app demande
« Accès à tous les fichiers », choisir d'abord **Continuer sans** et noter ce qui
ne marche plus : cette autorisation doit disparaître avant Google Play.

### Comptes et organisations

| N° | À faire | Attendu |
| --- | --- | --- |
| 1 | Se connecter avec l'email du super-admin, champ « Organisation » vide | Écran « Organisations » |
| 2 | Créer A et B, offre « Atelier », et noter chaque code | Un code d'invitation par organisation |
| 3 | Se déconnecter, « J'ai une invitation », arriver dans A comme `admin.a`, avec votre vraie adresse email | Menu avec « Administrateur · imprimerie-essai » |
| 4 | Réutiliser le même code avec un autre nom | Refusé |
| 5 | Administration > Invitations : inviter `admin.deux` (Administrateur), `operateur.a` (Utilisateur), `visite.a` (Imprimerie) | Trois codes ; les trois comptes arrivent |
| 6 | Se connecter avec Google sur un compte sans organisation | Demande de code d'invitation, aucune donnée visible |
| 7 | « Mot de passe oublié ? » avec l'adresse de `admin.a` | Email reçu ; le nouveau mot de passe fonctionne |

### Un lot normal, avec `operateur.a`

| N° | À faire | Attendu |
| --- | --- | --- |
| 8 | « Classer carte d'étudiant » : importer les cartes 1 à 4 et la copie exacte | Un doublon exact écarté, 4 cartes dans le lot |
| 9 | Lire les identifiants affichés | INE corrects, émetteur UTS, période 2026-2027 |
| 10 | Changer un numéro à la main | Alerte « Numéro saisi différent du numéro lu » ; remettre le bon |
| 11 | « Vérifier », « Valider le lot », « Préparer le PDF » | Aucune carte déjà imprimée ; PDF prêt |
| 12 | « Enregistrer », puis ouvrir le PDF | Planche A4 nette, cartes bien placées |
| 13 | Imprimer la planche sur papier simple et mesurer une carte à la règle | Noter largeur et hauteur en mm |
| 14 | Fermer complètement l'app, la rouvrir, « Mes lots en cours » | Le lot est retrouvé |
| 15 | « Confirmer l'impression » | « Impression confirmée » |

### Anti-doublon, contrôle et isolation

| N° | À faire | Attendu |
| --- | --- | --- |
| 16 | `operateur.a` : nouveau lot avec les cartes 1 et 5 | La carte 1 est signalée déjà imprimée |
| 17 | Demander sa réimpression avec un motif, terminer le lot | Accepté, motif conservé |
| 18 | `admin.a` : activer « Approuver chaque réimpression » ; `operateur.a` refait un lot avec la carte 2 | PDF bloqué jusqu'à l'approbation de `admin.a` |
| 19 | `operateur.a` : lot avec la carte 6, enregistrer le PDF, puis « Annuler le lot » | Motif exigé ; lot visible dans Administration > Contrôle |
| 20 | `visite.a` : « Classer carte de visite » avec la carte 1 | Refusé |
| 21 | `visite.a` : même chose avec la carte de visite inventée | Motif demandé, puis PDF |
| 22 | Arriver dans B comme `admin.b`, chercher `UTS-2026-2027-N00000000001` dans Administration > Historique | « Aucun événement conservé », aucune impression |
| 23 | `admin.b` : regarder le tableau de bord, les utilisateurs et le journal | **Rien** de A. Sinon, arrêter l'essai |

### Coupure, blocage, offre et données

| N° | À faire | Attendu |
| --- | --- | --- |
| 24 | `operateur.a` : importer la carte 7, passer en mode avion, continuer | Message clair, brouillon gardé, aucun PDF non tracé |
| 25 | Remettre internet et finir le lot | Une seule impression dans l'historique |
| 26 | Bloquer `operateur.a` depuis `admin.a` (second téléphone ou navigateur si possible) | L'opérateur est sorti de l'app ; débloquer ensuite |
| 27 | Super-admin : suspendre A ; `operateur.a` essaie un nouveau lot | Refusé, bandeau visible ; retirer ensuite la suspension |
| 28 | `admin.deux` : « Scanner PDF de cartes » avec le PDF | Résultats lisibles ; noter les cartes mal lues |
| 29 | `admin.a` : Administration > Données, exporter | Fichier enregistré, et il s'ouvre |
| 30 | `admin.deux` : Historique, chercher `UTS-2026-2027-N00000000003`, effacer avec un motif | La ligne « Imprimée … fois » disparaît ; trace au journal sans le numéro. L'ancienne impression reste listée jusqu'à la fin de sa durée |
| 31 | `visite.a` : « Mon compte » > « Supprimer mon compte » | Compte fermé, reconnexion refusée |
| 32 | Super-admin : icône « Plantages » | Liste vide, ou des erreurs à me transmettre |

L'essai est réussi si les lignes **1 à 5, 8, 11 à 12, 15 à 20 et 22 à 27** sont
OK. Les autres se corrigent sans tout recommencer.

## Partie 6 : le compte rendu

À copier dans notre conversation, sans mot de passe ni donnée réelle :

```text
Téléphone et version Android :
Lignes KO (numéro + message exact) :
Dimensions mesurées à la ligne 13 :
Cartes mal lues (lignes 9 et 28) :
Étape la plus lente ou la moins claire :
Plantages (type et lignes affichés) :
```

Lectures du jour : Firestore > **Usage**. La formule gratuite accepte 50 000
lectures, 20 000 écritures et 20 000 suppressions
[par jour](https://firebase.google.com/docs/firestore/quotas).

## Ce que cet essai ne prouve pas

- l'effacement automatique et les sauvegardes, qui demandent la facturation ;
- la version finale signée, plus rapide, à essayer avant toute diffusion ;
- la migration et le transfert des mots de passe : deuxième projet de test et
  [procédure](EXPLOITATION.md) ;
- le nombre de comptes par offre, que l'app n'applique pas encore.

Garder le projet de test : il servira aux prochains essais.
