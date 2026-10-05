# AGENTS.md — card_manager (Flutter)

**Projet :** card_manager — Scan, classement et export de cartes physiques
**Dépôt :** https://github.com/New7ech/card_manager
**Statut :** Brouillons locaux/offline ; comptes, rôles, historique des impressions et lots dans
Firebase ; Cloud Functions (formule Blaze) pour toutes les écritures sensibles (rôles, lots,
journal d'impression, rapports, rétention)
**SDK Dart requis :** `^3.11.4` (voir `pubspec.yaml` — source de vérité en cas de doute)

> Ce fichier est lu par les agents de codage IA (OpenAI Codex, Google Antigravity, Claude Code via
> `@AGENTS.md`, etc.) avant de commencer une tâche. Il décrit la stack **réellement installée**,
> pas une architecture idéale. En cas de doute, le `pubspec.yaml` et le code source priment sur ce
> document — merci de le corriger si un écart est constaté.

---

## 🎯 Objectif du projet

Outil interne utilisé par des employés pour :

- Scanner/importer des photos de cartes d'étudiant, identifier chaque carte (matricule), vérifier
  l'historique central des impressions, décider explicitement des réimpressions, générer un PDF
  planche A4 (action **Classement**, « Classer carte d'étudiant »).
- Dupliquer une carte unique en N copies pour impression (action **Duplication**, « Classer carte de
  visite », rôle `imprimerie` ou `admin`), chaque duplication étant tracée côté serveur.
- Scanner un PDF multi-pages via OCR natif Android pour en extraire les cartes/noms
  (action **OCR**).
- Prévenir automatiquement les administrateurs (rapport d'audit Telegram envoyé par le serveur) à
  chaque impression confirmée, et permettre à l'opérateur d'envoyer un rapport final.

## 🔧 Stack technique réelle

| Domaine | Détail |
|---|---|
| State management | **Aucun package dédié.** `StatefulWidget` + `setState()` partout. Ne pas introduire Riverpod, Provider, Bloc ou GetX sans demande explicite — ce serait un changement d'architecture majeur non sollicité. |
| Persistance | Journal d'activité détaillé **100% local** dans `app_db.json` (chemin via `path_provider` → `getApplicationSupportDirectory()`), lu/écrit par `DatabaseService` (singleton `.instance`). Brouillon de lot local `brouillon_lot_etudiant.json` (`StudentDraftStore`). Firestore : `users`, `cards`, `batches`, `print_events`, `duplication_events`, `report_recipients`, `report_dispatches`, `activity_feed` (index dans `firestore.indexes.json`). Pas de Hive, pas de SQLite. |
| Authentification | Firebase Auth via `AuthService` (singleton `.instance`) : Email/Password avec email synthétique déterministe `${username.trim().toLowerCase()}@cardmanager.internal`, et connexion Google via `google_sign_in`. La session est restaurée par Firebase Auth (`currentUser` / `authStateChanges()`), sans expiration 24h maison. |
| Cloud / backend | Firebase est utilisé pour Auth + Firestore des comptes/rôles/statuts et des agrégats d'activité du tableau de bord (`users/{uid}.stats`, `activity_feed`). Cloud Functions (`functions/`, Node 22, appelées via le package `cloud_functions`) pour les écritures que le client ne doit pas faire lui-même : `setUserRole`, `submitBatch`, `transitionBatch`, `confirmBatch`, `recordDuplication`, `sendReport`, et les déclencheurs `onBatchConfirmed`, `onUserCreated`, `purgeRetention` (quotidien). Pas d'API REST propre à l'app. Telegram Bot API appelée **uniquement par les Cloud Functions** (token dans Secret Manager : `TELEGRAM_BOT_TOKEN`) ; l'application n'appelle plus jamais Telegram. |
| OCR | Pont natif Android via `MethodChannel('com.cardmanager.card_manager/ocr')` (traitement Kotlin + Tesseract côté natif, hors du code Dart). |
| PDF | Packages `pdf` (génération) + `pdfx` (rendu/preview). |
| Sélection de fichiers | `image_picker`, `file_picker`. |
| Sécurité | Firebase Auth hash les mots de passe côté serveur. `flutter_secure_storage` ne sert plus qu'à effacer au démarrage le token Telegram stocké par les anciennes versions (`TelegramService.purgeLegacyLocalConfig`), `crypto` pour les hashes de doublons dans `HashService`, `permission_handler` pour les permissions locales. |
| UI | Material 3, `ColorScheme.fromSeed(seedColor: 0xFF1E3A8A)` — primaire bleu nuit `0xFF1E3A8A`, secondaire vert émeraude `0xFF10B981`. Textes et commentaires en français. |

## 🏗️ Architecture

```text
lib/
├── core/services/     # Singletons métier, appelés directement depuis les écrans (pas d'injection de dépendances) :
│   ├── auth_service.dart        # AuthService.instance — Firebase Auth + profils Firestore, profileChanges, requirePermission
│   ├── role_policy.dart         # AppRole / AppAction / RolePolicy — matrice des droits (Dart pur, testable)
│   ├── card_identifier.dart     # CardIdentifier — matricule/QR/code-barres normalisé, clé cards/{key}
│   ├── print_history_service.dart # PrintHistoryService — lecture de cards/{key} SUR LE SERVEUR uniquement
│   ├── student_batch.dart       # StudentBatchDraft — brouillon de lot, décisions, blocages (Dart pur)
│   ├── student_draft_store.dart # StudentDraftStore — brouillon local (reprise après fermeture / hors ligne)
│   ├── batch_state.dart         # BatchStatus / BatchStateMachine — miroir de functions/batch_state.js
│   ├── batch_service.dart       # BatchService.instance — transitions de lot via Cloud Functions
│   ├── database_service.dart    # DatabaseService.instance — logs/stats JSON locaux, ActivityLog
│   ├── telegram_service.dart    # TelegramService.instance — purge du token local des anciennes versions
│   ├── hash_service.dart        # Déduplication d'images par hash
│   ├── pdf_service.dart         # Génération des planches PDF
│   └── file_service.dart
├── screens/            # Écrans (StatefulWidget), pas de séparation domain/data/presentation :
│   ├── login_screen.dart / register_screen.dart
│   ├── home_screen.dart         # Contient MainMenuScreen (menu filtré par rôle + zone Maintenance admin)
│   ├── role_guard.dart          # RoleGuard — garde de route, réévaluée en temps réel
│   ├── student_batch_screen.dart # « Classer carte d'étudiant » : identification, historique, décisions, cycle du lot
│   ├── my_batches_screen.dart   # « Mes lots en cours » : confirmer / annuler un lot non terminé
│   ├── admin_history_tab.dart   # Onglet admin « Historique » : impressions par carte / par opérateur
│   ├── admin_reports_tab.dart   # Onglet admin « Rapports » : destinataires, envois, nouvelle tentative
│   ├── traceability_notice.dart # Mention de transparence (icône « Traçabilité » du menu)
│   └── admin_screen.dart        # Panneau d'administration (TabBarView)
└── main.dart           # Point d'entrée : init Firebase, init DatabaseService, routage via Firebase Auth,
                        # surveillance temps réel de users/{uid} (statut + rôle)
functions/              # Cloud Functions (Node) : index.js (déclarations), roles.js, batch_state.js,
                        # batches.js (règles métier pures), batch_ops.js (transactions Firestore),
                        # reports.js (rapports idempotents), retention.js (purge 4 mois), test/
firestore_tests/        # Tests des règles Firestore sur l'émulateur (dev uniquement)
firestore.rules         # Règles Firestore (source de vérité côté serveur)
```

Contrairement à d'autres projets de l'auteur (ex. DriveAuto, en Clean Architecture + Riverpod),
card_manager reste volontairement simple : services singletons appelés directement et UI en
`StatefulWidget`/`setState()`. Les Cloud Functions (`functions/`) sont réservées aux écritures
que le client ne doit pas pouvoir falsifier (rôles, puis journal d'impression et rapports) ; ne pas
importer Riverpod, Clean Architecture, une API REST ou d'autres fonctions serveur sans demande
explicite.

## 🔐 Modèle utilisateur (Firebase Auth + Firestore `users/{uid}`)

- Identité Firebase Auth Email/Password avec email synthétique déterministe :
  `${username.trim().toLowerCase()}@cardmanager.internal`
- Identité Firebase Auth Google pour les utilisateurs qui choisissent "Continuer avec Google".
- Profil Firestore `users/{uid}` :
  - `username`
  - `email` optionnel pour les comptes Google
  - `role` : `'admin'` | `'imprimerie'` | `'user'` ; **absent à l'inscription**. Rôle absent ou
    inconnu = aucun accès métier (message « Aucun role n'est attribue… »). Le champ `role` n'est
    jamais écrit par un client : uniquement par la Cloud Function `setUserRole` (ou à la main dans
    la console Firebase).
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
> attribue un. Les statuts `'blocked'` et `'deleted'` sont des décisions d'administration qui
> provoquent la déconnexion temps réel du compte concerné.

### Rôles et droits (`RolePolicy`)

| Rôle | Menu | Actions (`AppAction`) |
|---|---|---|
| `admin` | « Classer carte d'étudiant », « Classer carte de visite », zone **Maintenance** (Nettoyer les doublons, Scanner PDF OCR), panneau admin | toutes |
| `imprimerie` | « Classer carte de visite » | `classerCarteVisite` (duplication) |
| `user` | « Classer carte d'étudiant » | `classerCarteEtudiant` |

- La même matrice est appliquée à trois endroits, à garder synchronisés :
  `lib/core/services/role_policy.dart`, `firestore.rules`, `functions/roles.js`.
- Chaque méthode métier commence par `AuthService.instance.requirePermission(AppAction.x)` (ou
  `_ensureAllowed`) ; chaque route sensible est enveloppée dans `RoleGuard`. Cacher un bouton ne
  suffit jamais.
- Changement de rôle : choix explicite parmi les trois rôles dans le panneau admin →
  `AuthService.changeUserRole` → Cloud Function `setUserRole` (transaction : appelant admin actif,
  pas soi-même, rôle valide, dernier admin actif jamais rétrogradé, entrée `Modif Role` dans
  `activity_feed` écrite par le serveur).
- Règles Firestore : aucun droit pour un compte non `active` ; le propriétaire ne peut modifier
  que `email`, `provider`, `lastLoginAt`, `updatedAt` (et `stats.ocr` pour un admin, seul
  compteur encore tenu par le client) ; un admin ne modifie que `status` / remise à zéro des
  `stats` d'un **autre** compte ; aucune suppression physique de profil ; `activity_feed` en
  ajout seul, horodatage serveur obligatoire, actions client limitées aux actions admin et à
  l'OCR (les autres sont écrites par les Cloud Functions).

## 🪪 Identification des cartes et historique central

- Chaque carte d'étudiant est identifiée par un `CardIdentifier` (aujourd'hui : **matricule saisi
  ou corrigé à la main, obligatoire** ; l'OCR n'extrait que nom/prénom et aucun QR/code-barres
  n'est lu). Nom + prénom ne servent **jamais** de clé.
- Historique central Firestore `cards/{type_valeurEncodée}` (ex. `matricule_ETU-0001`) :
  `printCount`, `firstPrintedAt`, `lastPrintedAt`, `lastPrintedByUid`, `lastPrintedByName`,
  `lastBatchId`, `hasOperator` (repère de purge). Aucun nom d'étudiant. Lecture par clé pour `user`/`admin`, listing admin seul,
  **aucune écriture client** (écrit uniquement par la confirmation côté serveur).
- Avant tout PDF, `PrintHistoryService.fetch` lit l'historique avec `Source.server` : hors ligne
  ou en cas d'échec partiel, rien n'est déclaré « inédit » et la suite est bloquée.
- `StudentBatchDraft.blockingIssues()` bloque tant qu'une carte : n'a pas d'identifiant valide, a
  un identifiant en double dans le lot, n'a pas été vérifiée, ou est déjà imprimée sans décision
  (`retirer` ou `reimprimer` avec motif non vide). `attenteApprobation` est prévu pour un futur
  circuit d'approbation admin et reste bloquant.
- La déduplication MD5 (`HashService`) n'écarte que les doublons exacts d'un même lot ; ce n'est pas
  une protection contre les réimpressions.

## 🔁 Cycle de vie d'un lot (`batches/{batchId}`)

Toutes les transitions passent par les Cloud Functions (`BatchService` côté client) ; les règles
interdisent toute écriture client sur `batches`, `print_events`, `duplication_events`.

| De | Vers | Qui | Fonction |
|---|---|---|---|
| brouillon (local ou serveur) | contrôlé | propriétaire (`user`/`admin`) | `submitBatch` : relit `cards` **sur le serveur** ; refuse une carte déjà imprimée sans décision ou un motif vide |
| contrôlé | brouillon | propriétaire | `transitionBatch` |
| contrôlé | PDF préparé | propriétaire | `transitionBatch` + `pdfSha256` (le PDF n'est jamais stocké) |
| PDF préparé | enregistré localement / envoyé à l'imprimerie | propriétaire | `transitionBatch` |
| enregistré / envoyé | **impression confirmée** | propriétaire ou admin | `confirmBatch` (transaction) |
| tout état non terminal | annulé | propriétaire ou admin | `transitionBatch` |

- Une carte n'est marquée imprimée (`cards/{key}.printCount + 1`) **qu'à la confirmation**, jamais à la
  génération du PDF. `confirmBatch` relit chaque carte dans la transaction : si une carte a été
  imprimée entre-temps par un autre lot, rien n'est écrit et le lot revient en `brouillon`
  (`lastConflict`), à revérifier.
- Chaque impression confirmée crée `print_events/{batchId}_{cardKey}` (`kind` print/reprint,
  `reason`, `printIndex`, `operatorUid`/`operatorName`, `confirmedByUid`, `createdAt` serveur) :
  journal en ajout seul, non modifiable par aucun client.
- Le PDF porte dans l'espace entre les colonnes la mention « Lot <id> · date · opérateur · page ».
- Un lot enregistré/envoyé peut être confirmé plus tard depuis « Mes lots en cours ».
- Les décisions `pending_approval` sont refusées tant qu'aucun circuit d'approbation n'est activé.
- « Classer carte de visite » appelle `recordDuplication` **avant** de générer le PDF
  (`duplication_events`, `stats.duplication`, `activity_feed` écrits par le serveur).

## 📴 Hors ligne

- **Permis hors ligne** : importer les images, saisir/corriger les identifiants, retirer des cartes.
  Le brouillon est sauvegardé localement à chaque modification (`StudentDraftStore`, fichier
  `brouillon_lot_etudiant.json` dans le dossier de l'application, écritures sérialisées) et
  proposé à la reprise depuis « Classer carte d'étudiant ». Il ne contient ni historique ni
  décision de réimpression : à la reprise, tout est à revérifier en ligne. Il est effacé quand le
  lot est confirmé ou annulé.
- **Exige une connexion** : vérification de l'historique (`Source.server`), validation
  (`submitBatch`), toutes les transitions et la confirmation (Cloud Functions). Hors ligne, chaque
  étape échoue avec « Connexion requise » ; aucune carte n'est jamais déclarée inédite à partir
  d'un historique local ou du cache Firestore.
- **Coupure en cours de finalisation** : l'écran n'avance qu'après la réponse du serveur. Après un
  échec, il relit l'état du lot sur le serveur (`BatchService.fetchServerStatus`) : si la
  transition avait été appliquée mais la réponse perdue, l'écran s'aligne sur l'état serveur.
- Idempotence de la première validation : l'app génère l'identifiant du lot (20 caractères) et le
  transmet à `submitBatch`, qui crée le lot sous cet identifiant ; une nouvelle tentative ou une
  resynchronisation retrouve le même lot au lieu d'en créer un second.

## 📊 Journal d'activité (`ActivityLog`)

Chaque action métier mesurable appelle `DatabaseService.instance.logActivity(username, action, details, count: n)`.
Le champ `count` (`final int?`, nullable) porte la métrique numérique de l'action (ex. nombre de cartes)
pour alimenter `DatabaseService.stats` (`ActivityStats`) sans parser le texte libre de `details`.
Côté Firestore, les compteurs `users/{uid}.stats` et `activity_feed` des actions métier sont écrits
**par les Cloud Functions** : `confirmBatch` (`stats.impressionsConfirmees`, `stats.reimpressions`,
action `'Impression'`), `recordDuplication` (`stats.duplication`, action `'Duplication'`). Seul
l'OCR de maintenance (admin) passe encore par `AuthService.syncActivityToFirestore('OCR', …)`.
Le journal local enregistre `'Classement'` (count = cartes confirmées) à la confirmation d'un lot.
Les actions d'administration (`'Blocage'`, `'Deblocage'`, `'Suppression'`,
`'Reinitialisation Stats'`) sont publiees dans `activity_feed` via
`AuthService.logAdminActionToFirestore(action, details)` avec `count == null` ; `'Modif Role'` est
publiée par la Cloud Function `setUserRole`.
Le journal détaillé reste une fenêtre glissante locale par appareil, limitée à 2000 entrées.
Les totaux multi-utilisateurs du tableau de bord admin viennent désormais de Firestore
(`users/{uid}.stats` pour les KPI/top classeurs, `activity_feed` pour l'activité récente), pas de
`ActivityStats`.
`stats.classement` est un ancien compteur (PDF générés avant le contrôle des réimpressions) : il
n'augmente plus et reste affiché comme « ancien compteur » ; le tableau de bord se fonde sur
`stats.impressionsConfirmees`.
Les entrées créées avant l'ajout de `count` ont `count == null` et sont exclues des totaux agrégés.
Un admin peut remettre a zero les champs `stats.classement`, `stats.duplication`, `stats.ocr`,
`stats.impressionsConfirmees` et `stats.reimpressions` d'un utilisateur depuis le panneau
utilisateurs ; cette remise a zero ne supprime jamais l'historique `activity_feed`.

Actions connues : `'Connexion'`, `'Deconnexion'`, `'Echec Connexion'`, `'Blocage'`, `'Deblocage'`, `'Inscription'`,
`'Modif Role'`, `'Suppression'`, `'Reinitialisation Stats'`, `'Classement'` (journal local : cartes
d'un lot confirmé), `'Impression'` (Firestore : lot confirmé), `'Duplication'` (copies générées),
`'OCR'` (cartes scannées), `'Echec Rapport'` (Firestore : rapport non envoyé), `'Config Rapports'`
(journal local : destinataires modifiés).

## 📨 Rapports et rétention

- Destinataires : collection `report_recipients` (`label`, `chatId`, `kinds` ⊂ {`audit`, `final`},
  `active`), vide au départ, gérée uniquement par les admins (onglet **Rapports**). Le token n'est
  jamais dans Firestore, le dépôt ou les appareils.
- **Audit automatique** : `onBatchConfirmed` envoie le rapport aux destinataires `audit` dès qu'un
  lot passe en `impression_confirmee`, sans action de l'opérateur.
- **Rapport final** : bouton « Envoyer le rapport » (lot confirmé ou annulé) → `sendReport`
  (`kind: 'final'`), en une opération vers les destinataires `final`.
- Contenu minimal : lot, opérateur (nom d'utilisateur), dates (UTC), statut, nombre de cartes,
  réimpressions (identifiant + motif), cartes retirées, conflits, état du rapport d'audit. Ni nom
  d'étudiant, ni photo, ni PDF ; les cartes inédites ne sont pas listées.
- Idempotence : `report_dispatches/{batchId}_{kind}` (`sentTo`, bail `leaseUntil`) ; une nouvelle
  tentative ne renvoie qu'aux destinataires en échec. Tout échec (aucun destinataire, token absent,
  refus Telegram) passe en `status: 'failed'` + entrée `'Echec Rapport'` dans `activity_feed` ;
  les admins relancent depuis l'onglet **Rapports**.
- `onUserCreated` prévient les destinataires `audit` qu'un nouveau compte attend un rôle.
- **Rétention (4 mois)** : `purgeRetention` (chaque jour, 03:00 UTC) supprime lots, `print_events`,
  `duplication_events`, `report_dispatches` et `activity_feed` de plus de 120 jours, et efface
  l'opérateur et le lot des `cards` dont la dernière impression a plus de 120 jours. Reste sans
  limite : identifiant, `printCount`, dates de première/dernière impression. Le journal local
  `app_db.json` n'est pas concerné (fenêtre de 2000 entrées par appareil).
- Transparence : mention accessible par l'icône « Traçabilité » du menu, jamais imposée pendant le
  travail (`traceability_notice.dart`).

## 🧭 Panneau admin (`AdminScreen`, `lib/screens/admin_screen.dart`)

Onglets (5) : **Tableau de bord** (StreamBuilder Firestore sur `users` pour les KPIs/top classeurs
via `users/{uid}.stats`, et sur `activity_feed` pour l'activité récente multi-utilisateurs),
**Utilisateurs** (StreamBuilder Firestore sur `users`, blocage/déblocage, choix du rôle parmi
`admin`/`imprimerie`/`user` via `setUserRole`,
suppression logique via `status: 'deleted'`, remise a zero des compteurs `users/{uid}.stats`),
**Historique** (impressions par matricule ou par opérateur, lues sur le serveur), **Rapports**
(destinataires autorisés, envois récents, nouvelle tentative), **Journal** (historique local par
appareil, via `DatabaseService.logs`, non synchronisé Firestore).

## 🛠️ Commandes utiles

```bash
flutter pub get
flutter run
flutter build apk --release
flutter test
flutter analyze

# Cloud Functions : tests unitaires puis déploiement (formule Blaze)
npm --prefix functions install
npm --prefix functions test
firebase functions:secrets:set TELEGRAM_BOT_TOKEN   # saisi au clavier, jamais committé
firebase deploy --only functions,firestore:rules,firestore:indexes

# Transactions, rapports et rétention sur l'émulateur
firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix functions run test:emulator"

# Règles Firestore sur l'émulateur (Java requis), comptes fictifs
npm --prefix firestore_tests install
firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix firestore_tests test"
```

## 📝 Règles pour les agents IA

- Respecter le style existant : commentaires et textes UI en français, `StatefulWidget`/`setState`
  uniquement (pas de nouvelle lib de state management).
- Ne jamais committer de secrets (token Telegram, futures clés API tierces) : ils vont dans Secret
  Manager (`defineSecret` dans `functions/index.js`), jamais dans le dépôt, Firestore ou l'app.
- Ne pas réintroduire de stockage local des mots de passe ni de session maison : les comptes passent
  par Firebase Auth, et les rôles/statuts par Firestore `users/{uid}`.
- Toute nouvelle métrique doit passer par le champ structuré `count` de `ActivityLog`, jamais
  uniquement par du texte libre dans `details`.
- Avant de modifier le flux d'authentification ou le panneau admin, relire ce fichier ; après une
  modification qui change le comportement décrit ici, mettre ce fichier à jour dans le même commit.
