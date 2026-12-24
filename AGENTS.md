# AGENTS.md — card_manager (Flutter)

**Projet :** card_manager — Scan, classement et export de cartes physiques
**Dépôt :** https://github.com/New7ech/card_manager
**Statut :** Brouillons locaux/offline ; comptes, rôles, historique des impressions et lots dans
Firebase **formule gratuite (Spark)** : pas de serveur applicatif ni de Cloud Functions, toutes
les garanties reposent sur `firestore.rules` et sur des transactions Firestore côté application
**SDK Dart requis :** `^3.11.4` (voir `pubspec.yaml` — source de vérité en cas de doute)

> Ce fichier est lu par les agents de codage IA (OpenAI Codex, Google Antigravity, Claude Code via
> `@AGENTS.md`, etc.) avant de commencer une tâche. Il décrit la stack **réellement installée**,
> pas une architecture idéale. En cas de doute, le `pubspec.yaml` et le code source priment sur ce
> document — merci de le corriger si un écart est constaté.

---

## 🎯 Objectif du projet

Outil interne utilisé par des employés pour :

- Scanner/importer des photos de cartes d'étudiant, identifier chaque carte (automatiquement par
  l'empreinte du fichier, ou par matricule saisi), vérifier
  l'historique central des impressions, décider explicitement des réimpressions, générer un PDF
  planche A4 (action **Classement**, « Classer carte d'étudiant »).
- Dupliquer une carte unique en N copies pour impression (action **Duplication**, « Classer carte de
  visite », rôle `imprimerie` ou `admin`), chaque duplication étant tracée dans Firestore.
- Scanner un PDF multi-pages via OCR natif Android pour en extraire les cartes/noms
  (action **OCR**, « Scanner PDF de cartes », rôles `user` et `admin`).
- Informer les administrateurs : rapport d'audit créé automatiquement à chaque impression
  confirmée, rapport final publié par l'opérateur ; lus et partagés depuis l'application.

## 🔧 Stack technique réelle

| Domaine | Détail |
|---|---|
| State management | **Aucun package dédié.** `StatefulWidget` + `setState()` partout. Ne pas introduire Riverpod, Provider, Bloc ou GetX sans demande explicite — ce serait un changement d'architecture majeur non sollicité. |
| Persistance | Journal d'activité détaillé **100% local** dans `app_db.json` (chemin via `path_provider` → `getApplicationSupportDirectory()`), lu/écrit par `DatabaseService` (singleton `.instance`). Brouillon de lot local `brouillon_lot_etudiant.json` (`StudentDraftStore`). Firestore : `users`, `cards`, `batches`, `print_events`, `duplication_events`, `reports`, `activity_feed` (index dans `firestore.indexes.json`). Pas de Hive, pas de SQLite. |
| Authentification | Firebase Auth via `AuthService` (singleton `.instance`) : Email/Password avec email synthétique déterministe `${username.trim().toLowerCase()}@cardmanager.internal`, et connexion Google via `google_sign_in`. La session est restaurée par Firebase Auth (`currentUser` / `authStateChanges()`), sans expiration 24h maison. |
| Cloud / backend | Firebase Auth + Firestore uniquement, **formule Spark (gratuite)**. Pas de Cloud Functions, pas d'API REST. Les écritures sensibles sont des **transactions Firestore** (`FirestoreBatchBackend`, `AuthService.changeUserRole`) dont chaque étape est validée par `firestore.rules`. L'application n'appelle jamais Telegram : les rapports sont partagés manuellement par les admins. |
| Environnements | `AppEnvironment.current` (`app_environment.dart`), choisi par `--dart-define=CARD_ENV=emulateur\|test\|production`. **Défaut : émulateur local**, jamais la production. `android/app/build.gradle.kts` lit la même option (suffixe d'identifiant et libellé hors production, release sans environnement refusée). Pas de `google-services.json` : Firebase est initialisé uniquement depuis Dart. |
| OCR | Pont natif Android via `MethodChannel('com.cardmanager.card_manager/ocr')` (traitement Kotlin + Tesseract côté natif, hors du code Dart). |
| PDF | Packages `pdf` (génération) + `pdfx` (rendu/preview). |
| Sélection de fichiers | `image_picker`, `file_picker`. |
| Sécurité | Firebase Auth hash les mots de passe côté serveur. `flutter_secure_storage` ne sert plus qu'à effacer au démarrage le token Telegram stocké par les anciennes versions (`TelegramService.purgeLegacyLocalConfig`), `crypto` pour les hashes de doublons (`HashService`) et l'empreinte SHA-256 des PDF, `permission_handler` pour les permissions locales. |
| UI | Material 3, `ColorScheme.fromSeed(seedColor: 0xFF1E3A8A)` — primaire bleu nuit `0xFF1E3A8A`, secondaire vert émeraude `0xFF10B981`. Textes et commentaires en français. |

## 🏗️ Architecture

```text
lib/
├── core/services/     # Singletons métier, appelés directement depuis les écrans (pas d'injection de dépendances) :
│   ├── auth_service.dart        # AuthService.instance — Firebase Auth + profils Firestore, profileChanges, requirePermission, changeUserRole
│   ├── app_environment.dart     # AppEnvironment.current — projet Firebase, émulateurs, identifiant Google, bandeau
│   ├── local_data_directory.dart # localDataDirectory() — dossier local, séparé hors production
│   ├── role_policy.dart         # AppRole / AppAction / RolePolicy — matrice des droits (Dart pur, testable)
│   ├── card_identifier.dart     # CardIdentifier — matricule/QR/code-barres normalisé, clé cards/{key}
│   ├── print_history_service.dart # PrintHistoryService — lecture de cards/{key} SUR LE SERVEUR uniquement
│   ├── student_batch.dart       # StudentBatchDraft — brouillon de lot, décisions, blocages (Dart pur)
│   ├── student_draft_store.dart # StudentDraftStore — brouillon local (reprise après fermeture / hors ligne)
│   ├── batch_state.dart         # BatchStatus / BatchStateMachine — miroir des transitions de firestore.rules
│   ├── batch_backend.dart       # BatchBackend / FirestoreBatchBackend — transactions Firestore des lots
│   ├── batch_service.dart       # BatchService.instance — opérations de lot (rôles, transitions, confirmation par paquets)
│   ├── report_text.dart         # buildBatchReport — texte des rapports (Dart pur)
│   ├── retention_service.dart   # RetentionService — purge 4 mois lancée par l'app d'un admin
│   ├── database_service.dart    # DatabaseService.instance — logs/stats JSON locaux, ActivityLog
│   ├── telegram_service.dart    # TelegramService.instance — purge du token local des anciennes versions
│   ├── hash_service.dart        # Déduplication d'images par hash
│   ├── pdf_service.dart         # Génération des planches PDF (traçabilité du lot dans les propriétés du fichier)
│   └── file_service.dart
├── screens/            # Écrans (StatefulWidget), pas de séparation domain/data/presentation :
│   ├── login_screen.dart / register_screen.dart
│   ├── home_screen.dart         # Contient MainMenuScreen (menu filtré par rôle + zone Maintenance admin)
│   ├── role_guard.dart          # RoleGuard — garde de route, réévaluée en temps réel
│   ├── student_batch_screen.dart # « Classer carte d'étudiant » : identification, historique, décisions, cycle du lot
│   ├── my_batches_screen.dart   # « Mes lots en cours » : confirmer / reprendre / annuler un lot non terminé
│   ├── conflict_reasons_dialog.dart # Motifs pour les cartes imprimées entre-temps (confirmation en cours)
│   ├── admin_history_tab.dart   # Onglet admin « Historique » : impressions par carte / par opérateur
│   ├── admin_reports_tab.dart   # Onglet admin « Rapports » : rapports d'audit et finaux, lecture, partage
│   ├── traceability_notice.dart # Mention de transparence (icône « Traçabilité » du menu)
│   └── admin_screen.dart        # Panneau d'administration (TabBarView)
└── main.dart           # Point d'entrée : init Firebase, init DatabaseService, routage via Firebase Auth,
                        # surveillance temps réel de users/{uid} (statut + rôle)
firestore.rules         # Règles Firestore : SOURCE DE VÉRITÉ de toutes les garanties
firestore.indexes.json  # Index composites (historique par carte/opérateur, purge des cartes)
firestore_orgs.rules    # Règles multi-organisations (lot 1B) : testées, PAS ENCORE utilisées ni déployées
firestore_tests/        # Tests des deux jeux de règles sur l'émulateur (dev uniquement)
```

Contrairement à d'autres projets de l'auteur (ex. DriveAuto, en Clean Architecture + Riverpod),
card_manager reste volontairement simple : services singletons appelés directement et UI en
`StatefulWidget`/`setState()`. Le projet est sur la formule gratuite : ne pas introduire de Cloud
Functions (formule Blaze payante), d'API REST, Riverpod ni Clean Architecture sans demande
explicite. Une version Blaze (Cloud Functions + Telegram automatique) existe dans l'historique git
(commit `fc03b78` et suivants) si le projet change un jour de formule.

## 🔐 Modèle utilisateur (Firebase Auth + Firestore `users/{uid}`)

- Identité Firebase Auth Email/Password avec email synthétique déterministe :
  `${username.trim().toLowerCase()}@cardmanager.internal`
- Identité Firebase Auth Google pour les utilisateurs qui choisissent "Continuer avec Google".
- Profil Firestore `users/{uid}` :
  - `username`
  - `email` optionnel pour les comptes Google
  - `role` : `'admin'` | `'imprimerie'` | `'user'` ; **absent à l'inscription**. Rôle absent ou
    inconnu = aucun accès métier (message « Aucun role n'est attribue… »). Le champ `role` n'est
    écrit que par un admin actif, sur le compte d'un autre (`AuthService.changeUserRole`), ou à
    la main dans la console Firebase.
  - `status` : `'active'` | `'blocked'` | `'deleted'`
  - `provider` optionnel (ex. `'google.com'`)
  - `createdAt` : `FieldValue.serverTimestamp()`
- Aucun mot de passe n'est stocké sur l'appareil ; Firebase Auth le gère côté serveur. `bcrypt` et
  les comptes locaux ont été retirés : au démarrage, `DatabaseService.init` réécrit un ancien
  `app_db.json` sans sa clé `users` (hachages bcrypt), en conservant journaux et statistiques.
- `DatabaseService.User` (`id`, `username`, `role`, `status`, `createdAt`) n'est qu'un modèle
  applicatif léger pour l'UI ; la source de vérité est Firestore `users/{uid}`.
- Le premier administrateur est promu manuellement depuis la console Firebase en éditant le champ
  `role` du document Firestore `users/{uid}` à `'admin'` ; il n'existe plus d'écran dédié de
  configuration initiale.
- Le point d'entrée écoute en temps réel `users/{uid}` pour la session courante : si le document
  disparaît par sécurité, si `status != 'active'` (`'blocked'`, `'deleted'`, autre statut), ou si
  l'écoute est refusée, l'app déconnecte l'utilisateur et revient à l'écran de connexion avec un
  message explicite. Un changement de rôle est répercuté immédiatement : retour au menu principal
  (reconstruit selon le nouveau rôle) et message.

> **Inscription = session immédiate, sans rôle.** Un nouveau compte est créé `active` mais **sans
> rôle** : il voit seulement le message « aucun rôle attribué » jusqu'à ce qu'un admin lui en
> attribue un (onglet Utilisateurs, « Aucun (a attribuer) »). Les statuts `'blocked'` et
> `'deleted'` sont des décisions d'administration qui provoquent la déconnexion temps réel du
> compte concerné.

### Rôles et droits (`RolePolicy`)

| Rôle | Menu | Actions (`AppAction`) |
|---|---|---|
| `admin` | « Classer carte d'étudiant », « Scanner PDF de cartes », « Classer carte de visite », zone **Maintenance** (Nettoyer les doublons), panneau admin | toutes |
| `imprimerie` | « Classer carte de visite » | `classerCarteVisite` (duplication) |
| `user` | « Classer carte d'étudiant », « Mes lots en cours », « Scanner PDF de cartes » | `classerCarteEtudiant`, `scannerPdf` |

- La même matrice est appliquée à deux endroits, à garder synchronisés :
  `lib/core/services/role_policy.dart` et `firestore.rules`.
- Chaque méthode métier commence par `AuthService.instance.requirePermission(AppAction.x)` (ou
  `_ensureAllowed`) ; chaque route sensible est enveloppée dans `RoleGuard`. Cacher un bouton ne
  suffit jamais.
- Changement de rôle : choix explicite parmi les trois rôles dans le panneau admin →
  `AuthService.changeUserRole`, **transaction** qui relit l'appelant et la cible (si deux admins se
  rétrogradent mutuellement en même temps, la seconde transaction voit un appelant qui n'est plus
  admin et échoue) et écrit l'entrée `Modif Role` dans `activity_feed`. Les règles refusent toute
  modification de son propre rôle et tout rôle inconnu : il reste donc toujours au moins un admin.
- Règles Firestore : aucun droit pour un compte non `active` ; le propriétaire ne peut modifier
  que `email`, `provider`, `lastLoginAt`, `updatedAt` (et `stats.ocr` pour un `user`/`admin`,
  seul compteur encore tenu par le client) ; un admin ne modifie que `status`, `role` et la remise à
  zéro des `stats` d'un **autre** compte ; aucune suppression physique de profil.

## 🏢 Organisations (`firestore_orgs.rules`, lot 1B)

État transitoire : l'application lit encore les collections à la racine (`firestore.rules`). Elle
passera à `orgs/{orgId}/…` au lot 1C, dans un **nouveau** projet Firebase ; `firestore.rules`
disparaîtra alors. D'ici là, **toute correction d'une règle commune se fait dans les deux fichiers**.

- Structure : `orgs/{orgId}/{members,usernames,invitations,batches,cards,print_events,`
  `duplication_events,reports,activity_feed}`. `users/{uid}` ne garde que `orgId` et des dates.
- L'organisation vient du **chemin**, les droits de `orgs/{orgId}/members/{uid}`. Jamais de champ
  `orgId` à filtrer dans une requête, jamais de règle « collection group ».
- Un compte = une organisation, définitive. Arrivée par invitation (12 caractères, 7 jours, un seul
  usage) : fiche, `users/{uid}`, nom réservé et invitation utilisée dans une même transaction.
- Super-admin (`platform_admins/{uid}`, ajouté hors de l'app) : crée et renomme les organisations,
  invite des admins ; aucun accès aux lots, cartes, journaux ou membres. Il pourrait toutefois
  s'inviter comme admin avec un autre compte : l'invitation et le membre restent alors visibles.
- Tests : `suites/*.js` tournent sur les deux structures (`layouts.js`) ; `orgs_isolation.test.js`
  est la matrice d'accès croisés avec sa contre-épreuve. **Toute nouvelle collection s'y ajoute.**
- Limite Firestore (10 accès par opération, 20 par transaction) : `orgs_limits.test.js` garantit une
  marge pour la confirmation de 6 cartes. Le relancer avant d'ajouter un `get`/`exists`.

## 🪪 Identification des cartes et historique central

- Chaque carte d'étudiant est identifiée par un `CardIdentifier` :
  - **en priorité, l'INE lu sur la carte** (type `ine`) : à l'import, `CardTextReader` envoie
    chaque photo / PDF à l'OCR natif (`MethodChannel` …`/ocr`, méthode `recognizeText`,
    `CardTextRecognizer.kt` : Tesseract, première page PDF à 300 DPI, photo redressée EXIF) ;
    `CardTextParser` (Dart pur) en tire `EMETTEUR-PERIODE-INE`, ex.
    `ine_UJKZ-2026-2027-N04811420262` ou `ine_SOTRACO-20261005-N01188820261`. Émetteur :
    `SOTRACO`, université connue (`CardTextParser.universities`, à compléter), sinon `ETU` /
    `CARTE`. Période : année académique, sinon date de délivrance — une nouvelle année ou un
    abonnement renouvelé est donc une carte **inédite**, et la carte UJKZ et l'abonnement SOTRACO
    du même étudiant restent distincts. INE lu sans période : non utilisé (repli sur
    l'empreinte). Android uniquement ; la lecture est conservée dans le brouillon local ;
  - **à défaut, automatiquement** : empreinte SHA-256 du fichier image, tronquée à 32 caractères
    (type `empreinte`, clé `empreinte_<hex>`), calculée à l'import (`HashService.calculateSha256`,
    `StudentBatchDraft.setFingerprint`). Réimprimer le même fichier est détecté sans saisie ;
  - **matricule facultatif** : s'il est saisi (et valide), il remplace l'empreinte. Il est plus
    fiable : une carte re-photographiée ou modifiée change d'empreinte et paraîtrait inédite ;
  - le QR code des cartes ne contient pas l'INE et n'est pas lu. Nom + prénom ne servent
    **jamais** de clé ; un identifiant attribué à chaque import (ex. nom d'utilisateur + numéro)
    est proscrit car il rendrait toute réimpression « inédite ».
- Les conflits et rapports désignent une carte par sa clé ; `CardIdentifier.labelOfKey` affiche le
  matricule ou « empreinte XXXXXXXX ».
- Historique central Firestore `cards/{type_valeurEncodée}` (ex. `matricule_ETU-0001`) :
  `idType`, `printCount`, `firstPrintedAt`, `lastPrintedAt`, `lastPrintedByUid`,
  `lastPrintedByName`, `lastBatchId`, `hasOperator` (repère de purge). Aucun nom d'étudiant.
  Lecture par clé pour `user`/`admin`, listing admin seul. **Écriture uniquement dans la
  transaction de confirmation d'un lot** (règle `cardPrintOk`) ou purge de rétention par un admin.
- Avant tout PDF, `PrintHistoryService.fetch` lit l'historique avec `Source.server` : hors ligne
  ou en cas d'échec partiel, rien n'est déclaré « inédit » et la suite est bloquée.
- `StudentBatchDraft.blockingIssues()` bloque tant qu'une carte : n'a pas d'identifiant valide
  (fichier illisible sans matricule, ou matricule saisi invalide), a
  un identifiant en double dans le lot, n'a pas été vérifiée, ou est déjà imprimée sans décision
  (`retirer` ou `reimprimer` avec motif non vide). `attenteApprobation` est prévu pour un futur
  circuit d'approbation admin et reste bloquant (et refusé à la validation).
- La déduplication MD5 (`HashService`) n'écarte que les doublons exacts d'un même lot ; ce n'est pas
  une protection contre les réimpressions.

## 🔁 Cycle de vie d'un lot (`batches/{batchId}`)

Le client écrit les lots via `BatchService` → `FirestoreBatchBackend` (transactions) ; chaque
écriture est validée par les règles (`simpleMoveOk`, `resubmitOk`, `addReasonsOk`,
`confirmChunkOk`). Document : `ownerUid`, `ownerName`, `status`, `items` (détail des cartes, y
compris retirées), `itemKeys` (cartes à imprimer), `reasons` (clé → motif de réimpression),
`cardCount`, `reprintCount`, `removedCount`, `confirmedKeys`, `confirmedCount`, dates serveur.
Les transactions lisent le lot (ou le rapport final) **avant** de le créer : les règles autorisent
donc la lecture d'un document inexistant (`resource == null`), qui ne révèle rien. Les tests de
`firestore_tests/lot_client.js` reproduisent ces transactions telles que l'app les exécute.

| De | Vers | Qui |
|---|---|---|
| brouillon (local, ou serveur) | contrôlé | propriétaire (`user`/`admin`) ; identifiant de lot proposé par l'app (20 caractères) |
| contrôlé | brouillon / PDF préparé (`pdfSha256` obligatoire, le PDF n'est jamais stocké) / annulé | propriétaire (annulation : aussi un admin) |
| PDF préparé | enregistré localement / envoyé à l'imprimerie / annulé | propriétaire (annulation : aussi un admin) |
| enregistré / envoyé | brouillon (conflit avant toute confirmation) / annulé | propriétaire (annulation : aussi un admin) |
| enregistré / envoyé / **confirmation en cours** | confirmation en cours / **impression confirmée** | propriétaire ou admin, par paquets |

- **Confirmation par paquets de 6 cartes au plus** (limite d'accès des règles) : chaque paquet est
  une transaction qui, pour chaque carte, écrit `cards/{key}` (`printCount + 1`) et
  `print_events/{batchId}_{key}`, puis ajoute les clés à `confirmedKeys`. Les règles lient les
  trois écritures : aucune ne passe sans les deux autres. Une réimpression (carte déjà imprimée)
  exige le motif présent dans `reasons`.
- Une carte n'est marquée imprimée **qu'à la confirmation**, jamais à la génération du PDF. Deux
  opérateurs ne peuvent pas confirmer la même carte inédite en parallèle : la seconde transaction
  relit la carte déjà imprimée et exige un motif.
- Carte imprimée entre-temps par un autre lot : avant tout paquet confirmé, le lot revient en
  `brouillon` (à revérifier) ; en cours de confirmation, un motif est demandé
  (`conflict_reasons_dialog.dart`, `BatchService.resolveConflicts`, ajout seulement) puis la
  confirmation reprend. Un lot en « confirmation en cours » ne peut plus être annulé.
- Le dernier paquet passe le lot en `impression_confirmee` **et crée le rapport d'audit**
  `reports/{batchId}_audit` dans la même transaction (exigé par les règles).
- Journaux `print_events` et `duplication_events` en ajout seul : aucune modification ; suppression
  par un admin seulement après 4 mois.
- Traçabilité du PDF : « Lot <id> - date - opérateur » est enregistré dans les **propriétés** du
  fichier (titre/sujet), jamais imprimé sur la planche ; l'empreinte SHA-256 du PDF est enregistrée
  dans le lot (`pdfSha256`).
- « Enregistrer » ouvre la fenêtre Android « Enregistrer sous » (`FilePicker.saveFile`) : le PDF,
  généré dans le dossier privé de l'app (invisible depuis « Fichiers »), est copié à l'endroit
  choisi (ex. Téléchargements). Le lot ne passe à « enregistré localement » que si la copie a
  réussi ; « Enregistrer une copie » reste disponible jusqu'à la confirmation.
- Cartes **déjà imprimées retirées du lot** : à « Valider le lot », avant l'appel serveur, leurs
  images sont rangées automatiquement dans un sous-dossier `deja_imprimee`
  (`FileService.moveFilesToFolder`, comme le tri des doublons) : déplacées à côté de l'original
  (ordinateur, ou Android avec « Accès à tous les fichiers » pour une image de `/storage/`), sinon
  copiées dans le stockage externe de l'app. Le chemin de la carte est mis à jour dans le
  brouillon ; un fichier déjà présent n'est jamais écrasé. Rien sur le web. Journal local
  `'Rangement'` (count = cartes rangées). Une carte rangée disparaît de la liste affichée (comme
  un doublon écarté) mais reste dans `items` du lot comme carte retirée. Pour que les vrais
  fichiers soient déplacés, l'import « Depuis un dossier » de « Classer carte d'étudiant » suit
  la logique du nettoyage des doublons : demande « Accès à tous les fichiers »
  (`_requestFullStorageAccess`) puis lit le vrai dossier (`FileService.pickFolder`), en ignorant
  les fichiers déjà dans `deja_imprimee`. Une image venant de la galerie est une copie privée :
  elle ne peut qu'être copiée.
- Un lot enregistré/envoyé peut être confirmé (ou repris) plus tard depuis « Mes lots en cours ».
- « Classer carte de visite » appelle `BatchService.recordDuplication` **avant** de générer le PDF :
  transaction `duplication_events` + `activity_feed` `'Duplication'` (refus hors ligne).

## 📴 Hors ligne

- **Permis hors ligne** : importer les images, saisir/corriger les identifiants, retirer des cartes.
  Le brouillon est sauvegardé localement à chaque modification (`StudentDraftStore`, fichier
  `brouillon_lot_etudiant.json` dans le dossier de l'application, écritures sérialisées) et
  proposé à la reprise depuis « Classer carte d'étudiant ». Il ne contient ni historique ni
  décision de réimpression : à la reprise, tout est à revérifier en ligne. Il est effacé quand le
  lot est confirmé ou annulé.
- **Exige une connexion** : vérification de l'historique (`Source.server`), validation, toutes les
  transitions, la confirmation, le rapport final et la duplication — ce sont des transactions
  Firestore, qui échouent hors ligne au lieu d'être mises en file. Message « Connexion requise » ;
  aucune carte n'est jamais déclarée inédite à partir d'un historique local ou du cache.
- **Coupure en cours de finalisation** : l'écran n'avance qu'après la réponse du serveur. Après un
  échec, il relit l'état du lot sur le serveur (`BatchService.fetchServerStatus`) : si la
  transaction avait été appliquée mais la réponse perdue, l'écran s'aligne sur l'état serveur.
- Idempotence de la première validation : l'app génère l'identifiant du lot et le réutilise ; une
  nouvelle tentative ou une resynchronisation retrouve le même lot au lieu d'en créer un second.

## 📊 Journal d'activité (`ActivityLog`)

Chaque action métier mesurable appelle `DatabaseService.instance.logActivity(username, action, details, count: n)`.
Le champ `count` (`final int?`, nullable) porte la métrique numérique de l'action (ex. nombre de cartes)
pour alimenter `DatabaseService.stats` (`ActivityStats`) sans parser le texte libre de `details`.
Le journal local enregistre `'Classement'` (count = cartes confirmées) à la confirmation d'un lot.

Côté Firestore (`activity_feed`, champ optionnel `refId`), les règles n'acceptent que :
`'Impression'` (lot confirmé référencé, `count` = `cardCount` du lot), `'Duplication'`
(`count` = copies de l'événement référencé), `'OCR'` (`user`/`admin`), et les actions d'administration
`'Blocage'`, `'Deblocage'`, `'Suppression'`, `'Reinitialisation Stats'`, `'Modif Role'` (admin,
`count == null`, via `AuthService.logAdminActionToFirestore` ou la transaction de changement de
rôle). Horodatage serveur obligatoire ; ajout seul.

Le tableau de bord admin **calcule** les impressions confirmées, réimpressions, top classeurs et
copies à partir des lots confirmés et de `duplication_events` (fenêtre des 4 derniers mois, du
fait de la rétention) : aucun compteur modifiable par les appareils. `users/{uid}.stats` ne sert
plus qu'à l'OCR et aux anciens compteurs gelés (`stats.classement`, affiché « ancien compteur »).
Un admin peut remettre a zero les champs `stats.*` d'un utilisateur ; cela ne supprime jamais
l'historique.

Le journal détaillé local reste une fenêtre glissante par appareil, limitée à 2000 entrées. Les
entrées créées avant l'ajout de `count` ont `count == null` et sont exclues des totaux agrégés.

Actions connues : `'Connexion'`, `'Deconnexion'`, `'Echec Connexion'`, `'Blocage'`, `'Deblocage'`, `'Inscription'`,
`'Modif Role'`, `'Suppression'`, `'Reinitialisation Stats'`, `'Classement'` (journal local : cartes
d'un lot confirmé), `'Impression'` (Firestore : lot confirmé), `'Duplication'` (copies générées),
`'OCR'` (cartes scannées), `'Rangement'` (journal local : cartes déjà imprimées retirées rangées
dans `deja_imprimee`).

## 📨 Rapports et rétention

- Collection `reports/{batchId}_{audit|final}` : `batchId`, `kind`, `ownerUid`, `ownerName`,
  `createdByUid`, `createdAt`, `seenBy`. Aucun texte stocké : le contenu est reconstruit à la
  lecture depuis le lot et `print_events` (`report_text.dart`), qui font foi.
- **Audit automatique** : créé dans la transaction du dernier paquet de confirmation, sans action
  de l'opérateur ; impossible de confirmer un lot sans lui (règles).
- **Rapport final** : bouton « Envoyer le rapport » (lot confirmé ou annulé) →
  `BatchService.sendReport` ; identifiant fixe, donc une seule publication (une nouvelle
  tentative répond « aucun doublon »). Hors ligne : refus explicite, rien n'est publié.
- Destinataires autorisés = les administrateurs de l'application (onglet **Rapports**, nouveaux
  rapports signalés jusqu'à lecture via `seenBy`). Bouton « Partager » pour l'envoyer sur
  Telegram/WhatsApp depuis le téléphone de l'admin. **Aucun token** n'existe nulle part.
- Contenu minimal : lot, opérateur (nom d'utilisateur), dates, statut, nombre de cartes,
  réimpressions (identifiant + motif), cartes retirées, motif d'annulation. Ni nom d'étudiant, ni
  photo, ni PDF ; les cartes inédites ne sont pas listées.
- **Rétention (4 mois)** : `RetentionService.purgeExpiredOncePerSession`, lancé à l'ouverture du
  panneau admin, supprime lots, `print_events`, `duplication_events`, `reports` et
  `activity_feed` de plus de 121 jours, et efface l'opérateur et le lot des `cards` dont la
  dernière impression a plus de 121 jours (un jour de marge sur l'horloge du téléphone). Les
  règles n'autorisent ces suppressions qu'aux admins et après 120 jours. Reste sans limite :
  identifiant, `printCount`, dates de première/dernière impression. Le journal local
  `app_db.json` n'est pas concerné (fenêtre de 2000 entrées par appareil).
- Transparence : mention accessible par l'icône « Traçabilité » du menu, jamais imposée pendant le
  travail (`traceability_notice.dart`).

## 🧭 Panneau admin (`AdminScreen`, `lib/screens/admin_screen.dart`)

Onglets (5) : **Tableau de bord** (StreamBuilder Firestore sur `users`, les lots confirmés et
`duplication_events` pour les KPIs/top classeurs, et sur `activity_feed` pour l'activité récente),
**Utilisateurs** (StreamBuilder Firestore sur `users`, blocage/déblocage, choix du rôle parmi
`admin`/`imprimerie`/`user`, suppression logique via `status: 'deleted'`, remise a zero des
compteurs `users/{uid}.stats`), **Historique** (impressions par matricule ou par opérateur, lues
sur le serveur), **Rapports** (rapports d'audit et finaux, lecture, partage), **Journal**
(historique local par appareil, via `DatabaseService.logs`, non synchronisé Firestore).
L'ouverture du panneau lance la purge de rétention.

## 🛠️ Commandes utiles

```bash
flutter pub get
flutter run                      # émulateur local (voir README.md)
node outils/comptes_fictifs.mjs  # comptes fictifs dans l'émulateur
flutter build apk --release --dart-define=CARD_ENV=production
flutter test
flutter analyze --no-fatal-infos

# Publication des règles et index (formule gratuite, aucune carte requise)
firebase deploy -P production --only firestore:rules,firestore:indexes

# Règles Firestore sur l'émulateur (Java requis), comptes fictifs
npm --prefix firestore_tests install
firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix firestore_tests test"
```

## 📝 Règles pour les agents IA

- Ne jamais utiliser `CARD_ENV=production` ni `-P production` pour un essai : émulateur et données
  fictives seulement. Ne pas réintroduire `google-services.json`.
- Version de Flutter fixée dans `.fvmrc`, lue par la CI (`.github/workflows/verifications.yml`) ;
  la changer avec `pubspec.lock` dans le même commit. Flutter 3.50 et plus refuse les versions
  actuelles de Gradle, AGP et Kotlin : les mettre à jour d'abord.
- Respecter le style existant : commentaires et textes UI en français, `StatefulWidget`/`setState`
  uniquement (pas de nouvelle lib de state management).
- Ne jamais committer de secrets (token Telegram, futures clés API tierces). Sur la formule
  gratuite, aucun secret n'est nécessaire : ne pas en réintroduire dans l'app ou Firestore.
- Toute écriture Firestore sensible doit être validée par `firestore.rules` **et** couverte par un
  test dans `firestore_tests/` ; garder `batch_state.dart` aligné sur les transitions des règles.
- Ne pas réintroduire de stockage local des mots de passe ni de session maison : les comptes passent
  par Firebase Auth, et les rôles/statuts par Firestore `users/{uid}`.
- Toute nouvelle métrique doit passer par le champ structuré `count` de `ActivityLog`, jamais
  uniquement par du texte libre dans `details`.
- Avant de modifier le flux d'authentification ou le panneau admin, relire ce fichier ; après une
  modification qui change le comportement décrit ici, mettre ce fichier à jour dans le même commit.
