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
- Impression groupée des étudiants, **sans compte** (bouton « Étudiant : imprimer les cartes de
  mon groupe » de l'écran de connexion) : un groupe rassemble ses cartes, paie 125 FCFA par carte
  **avant** d'obtenir le PDF, puis l'apporte à l'imprimerie. Voir « Impression groupée ».
- Informer les administrateurs : rapport d'audit créé automatiquement à chaque impression
  confirmée, rapport final publié par l'opérateur ; lus et partagés depuis l'application.

## 🔧 Stack technique réelle

| Domaine | Détail |
|---|---|
| State management | **Aucun package dédié.** `StatefulWidget` + `setState()` partout. Ne pas introduire Riverpod, Provider, Bloc ou GetX sans demande explicite — ce serait un changement d'architecture majeur non sollicité. |
| Persistance | Journal d'activité détaillé **100% local** dans `app_db_{orgId}.json` (chemin via `path_provider` → `getApplicationSupportDirectory()`), lu/écrit par `DatabaseService` (singleton `.instance`). Brouillon de lot local `brouillon_lot_etudiant_{uid}.json` (`StudentDraftStore`, un par compte). Firestore : tout sous `orgs/{orgId}`, voir « Organisations » (index dans `firestore.indexes.json`). Pas de Hive, pas de SQLite. |
| Authentification | Firebase Auth via `AuthService` (singleton `.instance`) : Email/Password avec le vrai email, ou à défaut une adresse technique `nom@{orgId}.cardmanager.internal` ; et connexion Google via `google_sign_in`. La session est restaurée par Firebase Auth (`currentUser` / `authStateChanges()`), sans expiration 24h maison. |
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
│   ├── org_paths.dart           # OrgPaths.current / RootPaths — SEUL endroit où un chemin Firestore est écrit
│   ├── account_identity.dart    # Noms, adresses techniques, InviteCode (Dart pur)
│   ├── organisation_service.dart # OrganisationService — invitations ; création d'organisation (super-admin)
│   ├── last_organisation.dart   # Dernière organisation saisie à la connexion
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
│   ├── admin_actions.dart       # AdminActions — chaque action admin et sa trace dans une même transaction
│   ├── database_service.dart    # DatabaseService.instance — logs/stats JSON locaux, ActivityLog
│   ├── telegram_service.dart    # TelegramService.instance — purge du token local des anciennes versions
│   ├── retention.dart           # RetentionPeriods — durées de conservation et dates de fin
│   ├── organisation_export.dart # OrganisationExport — export JSON complet
│   ├── private_pdfs.dart        # PrivatePdfs — PDF privés et leur nettoyage
│   ├── firestore_cache.dart     # FirestoreCache — effacement du cache à la déconnexion
│   ├── hash_service.dart        # Déduplication d'images par hash
│   ├── group_print_order.dart   # GroupPrintOrder / GroupPrintPricing — impression groupée, péage par carte (Dart pur)
│   ├── group_print_receipts.dart # GroupPrintReceiptStore — PDF payés et reçus gardés sur l'appareil (30 jours au plus)
│   ├── payment_gateway.dart     # PaymentGateway / TestPaymentGateway — paiement du péage (mode test seulement)
│   ├── pdf_service.dart         # Génération des planches PDF (traçabilité du lot dans les propriétés du fichier)
│   └── file_service.dart
├── screens/            # Écrans (StatefulWidget), pas de séparation domain/data/presentation :
│   ├── login_screen.dart / register_screen.dart # connexion / arrivée avec un code d'invitation
│   ├── group_print_screen.dart  # « Impression groupée » des étudiants, sans compte ni Firebase
│   ├── session_gate.dart        # SessionGate — users/{uid} → organisation, invitation ou super-admin
│   ├── my_account_screen.dart   # « Mon compte » : mot de passe, email de récupération
│   ├── admin_invitations_tab.dart / invitation_dialog.dart # Onglet « Invitations », code à partager
│   ├── platform_screen.dart     # Super-admin : organisations et leurs admins
│   ├── home_screen.dart         # Contient MainMenuScreen (menu filtré par rôle + zone Maintenance admin)
│   ├── role_guard.dart          # RoleGuard — garde de route, réévaluée en temps réel
│   ├── student_batch_screen.dart # « Classer carte d'étudiant » : identification, historique, décisions, cycle du lot
│   ├── my_batches_screen.dart   # « Mes lots en cours » : confirmer / reprendre / annuler un lot non terminé
│   ├── conflict_reasons_dialog.dart # Motifs pour les cartes imprimées entre-temps (confirmation en cours)
│   ├── admin_control_tab.dart   # Onglet admin « Contrôle » : réimpressions à approuver, sorties à vérifier
│   ├── duplication_dialog.dart  # « Classer carte de visite » : copies et motif
│   ├── admin_history_tab.dart   # Onglet admin « Historique » : impressions par carte / par opérateur
│   ├── admin_data_tab.dart      # Onglet admin « Données » : durées, export
│   ├── ocr_report.dart          # Rapport OCR, sans nom par défaut
│   ├── admin_reports_tab.dart   # Onglet admin « Rapports » : rapports d'audit et finaux, lecture, partage
│   ├── traceability_notice.dart # Mention de transparence (icône « Traçabilité » du menu)
│   └── admin_screen.dart        # Panneau d'administration (TabBarView)
└── main.dart           # Point d'entrée : init Firebase, routage via Firebase Auth et SessionGate,
                        # surveillance temps réel de orgs/{orgId}/members/{uid} (statut + rôle)
firestore.rules         # Règles Firestore : SOURCE DE VÉRITÉ de toutes les garanties
firestore.indexes.json  # Index composites (tableau de bord, historique par carte/opérateur, dates d'effacement TTL)
firestore_tests/        # Tests des règles sur l'émulateur (dev uniquement)
```

Contrairement à d'autres projets de l'auteur (ex. DriveAuto, en Clean Architecture + Riverpod),
card_manager reste volontairement simple : services singletons appelés directement et UI en
`StatefulWidget`/`setState()`. Le projet est sur la formule gratuite : ne pas introduire de Cloud
Functions (formule Blaze payante), d'API REST, Riverpod ni Clean Architecture sans demande
explicite. Une version Blaze (Cloud Functions + Telegram automatique) existe dans l'historique git
(commit `fc03b78` et suivants) si le projet change un jour de formule.

## 🔐 Modèle utilisateur (Firebase Auth + Firestore)

- `users/{uid}` ne contient que `orgId` et des dates : il dit à quelle organisation appartient le
  compte. Il n'est jamais modifiable vers une autre organisation.
- `orgs/{orgId}/members/{uid}` est la fiche du membre et la **source de vérité** des droits :
  `username`, `email` facultatif, `role` (`'admin'` | `'imprimerie'` | `'user'`), `status`
  (`'active'` | `'blocked'` | `'deleted'`), `provider`, `inviteCode`, dates. Le rôle vient de
  l'invitation ; seul un admin actif le change ensuite, sur le compte d'un autre
  (`AuthService.changeUserRole`).
- Un nom d'utilisateur est unique **dans son organisation** (`usernames/{nom}`). La connexion se
  fait par email, ou par nom + organisation (`loginEmail`).
- **Pas d'inscription libre** : on arrive avec un code `organisation/ABCD-EFGH-2345`
  (`AuthService.joinWithNewAccount`, ou `joinWithCurrentAccount` pour un compte déjà connecté).
- Mot de passe oublié : par email seulement. Sans email, l'admin renvoie une invitation ; l'ancien
  nom reste réservé.
- Aucun mot de passe n'est stocké sur l'appareil. `DatabaseService.User` n'est qu'un modèle léger
  pour l'UI.
- Session : `SessionGate` lit `users/{uid}` puis `AuthService.openSession` ouvre l'organisation
  (`OrgPaths`, journal et brouillon locaux). `_BlockWatcher` écoute ensuite la fiche du membre :
  disparue, non active ou illisible = déconnexion avec un message ; rôle changé = retour au menu.
- Dans une transaction, ne pas compter sur une exception Dart pour transporter un motif : sur le web
  Firestore ne la rend pas telle quelle (voir `refuse` dans `_join`).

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

## 🏢 Organisations

**Ne pas publier ces règles dans `gestioncarte-8c596`** : ses données sont encore à la racine et
l'application en service perdrait tout accès. `AppEnvironment.productionOpen` reste `false` tant que
la migration vers le nouveau projet Firebase (lot 1G) n'est pas faite.

- Structure : `orgs/{orgId}/{members,usernames,invitations,batches,cards,print_events,`
  `duplication_events,export_events,student_images,reports,activity_feed}`. `users/{uid}` ne garde que `orgId` et des dates.
- Aucun `.collection(` ni chemin de document hors de `org_paths.dart` (`test/org_paths_test.dart`).
- L'organisation vient du **chemin**, les droits de `orgs/{orgId}/members/{uid}`. Jamais de champ
  `orgId` à filtrer dans une requête, jamais de règle « collection group ».
- Un compte = une organisation, définitive. Arrivée par invitation (12 caractères, 7 jours, un seul
  usage) : fiche, `users/{uid}`, nom réservé et invitation utilisée dans une même transaction.
- Super-admin (`platform_admins/{uid}`, ajouté hors de l'app) : crée et renomme les organisations,
  invite des admins ; aucun accès aux lots, cartes, journaux ou membres. Il pourrait toutefois
  s'inviter comme admin avec un autre compte : l'invitation et le membre restent alors visibles.
- Cache hors ligne de Firestore : effacé à la déconnexion (`FirestoreCache`). Android : tout de suite ;
  ordinateur, ou effacement interrompu : au démarrage suivant, grâce au fichier `cache_a_effacer`.
  Web : cache en mémoire seulement. Ne jamais se connecter sans attendre `FirestoreCache.ready`.
- Tests : `suites/*.js` écrivent les chemins relatifs à une organisation (`layouts.js`) ; `orgs_isolation.test.js`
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
  `lastPrintedByName`, `lastBatchId`, `hasOperator`, `expireAt` (date d'effacement). Aucun nom d'étudiant.
  Lecture par clé pour `user`/`admin`, listing admin seul. **Écriture uniquement dans la
  transaction de confirmation d'un lot** (règle `cardPrintOk`) ; aucune suppression.
- Avant tout PDF, `PrintHistoryService.fetch` lit l'historique avec `Source.server` : hors ligne
  ou en cas d'échec partiel, rien n'est déclaré « inédit » et la suite est bloquée.
- `StudentBatchDraft.blockingIssues()` bloque tant qu'une carte : n'a pas d'identifiant valide
  (fichier illisible sans matricule, ou matricule saisi invalide), a
  un identifiant en double dans le lot, n'a pas été vérifiée, ou est déjà imprimée sans décision
  (`retirer` ou `reimprimer` avec motif non vide).
- **Numéro saisi différent du numéro lu** (`BatchCard.replacedReading`) : signalé sur la carte,
  tracé dans le lot (`readValue`, `mismatchCount`), et l'historique du numéro lu est vérifié aussi.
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
- **Sortie du PDF** (« Enregistrer », copie, partage) : `BatchService.recordExport` écrit
  `export_events/{id}` et met à jour le lot (`exportCount`, `exportedKeys`, `toReview: true`)
  **avant** que le fichier quitte l'app ; hors ligne, il ne sort pas. Une fenêtre « Enregistrer
  sous » annulée compte donc comme une sortie demandée. Sans sortie tracée, les règles refusent
  « enregistré » et « envoyé ».
- **Annuler après une sortie** exige un motif (3 caractères), admin compris.
- `toReview` ne retombe à la confirmation que si toutes les cartes sorties sont confirmées, sans
  écart de numéro ni motif ajouté après coup (`lateReasons`). Sinon un admin **autre que
  l'opérateur** classe la sortie avec une note (`AdminActions.reviewExport`).
- **Approbation des réimpressions** (option `reprintApproval` de l'organisation, désactivée par
  défaut) : un admin autre que l'opérateur approuve ou refuse carte par carte
  (`approvals` / `refusals`). Une décision ne vaut que pour le motif lu. Le PDF est bloqué tant
  qu'une carte est en attente ou refusée ; l'opérateur peut la retirer et continuer.
- Journaux (`print_events`, `export_events`, `duplication_events`, `activity_feed`, `reports`) et
  lots en ajout seul : **aucune suppression depuis l'app, admin compris** (voir « Rétention »).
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
  transaction `duplication_events` (copies, empreinte, motif) + `activity_feed` `'Duplication'`
  (refus hors ligne). Refusé si l'image est connue comme carte d'étudiant
  (`student_images/{empreinte}`, écrit à la validation d'un lot) ou si un identifiant d'étudiant
  est lu sur la carte (Android seulement, contrôle fait par l'app). Limite : une image modifiée a
  une autre empreinte.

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
`'Blocage'`, `'Deblocage'`, `'Suppression'`, `'Reinitialisation Stats'`, `'Modif Role'`,
`'Option Approbation'`, `'Duree Conservation'`, `'Export Donnees'`, `'Effacement Carte'`, `'Approbation Reimpression'`, `'Refus Reimpression'`, `'Verification Sortie'` (admin,
`count == null`, via `AdminActions` : l'action porte `adminLogId` et les règles exigent la trace
dans la même transaction, sinon l'action échoue), et `'Depart'` (membre non admin qui supprime son
compte). Horodatage serveur obligatoire ; ajout seul.

Le tableau de bord admin **calcule** les impressions confirmées, réimpressions, top classeurs et
copies à partir des lots confirmés et de `duplication_events` (requêtes bornées aux 4
derniers mois) : aucun compteur modifiable par les appareils. `users/{uid}.stats` ne sert
plus qu'à l'OCR et aux anciens compteurs gelés (`stats.classement`, affiché « ancien compteur »).
Un admin peut remettre a zero les champs `stats.*` d'un utilisateur ; cela ne supprime jamais
l'historique.

Le journal détaillé local reste une fenêtre glissante par appareil, limitée à 2000 entrées et à
120 jours (tri à l'ouverture). Les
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
- **Rétention** : chaque document daté porte `expireAt`, **obligatoire à la création et figé** par les
  règles. La purge est faite par Firestore (TTL, `fieldOverrides` de `firestore.indexes.json`), donc
  sans admin, sans super-admin et sans code dans l'app. Elle **exige la formule Blaze** ; l'émulateur
  ne l'exécute pas. Sans elle, rien n'est effacé automatiquement.
- Durées par organisation (`RetentionPeriods`, onglet « Données ») : journaux 120 (défaut), 180, 365
  ou 730 jours ; historique des cartes 365 (défaut), 730 ou 1095 jours, jamais moins que les journaux.
  Listes à garder identiques dans `retention.dart` et `firestore.rules`. Un changement ne touche que
  les nouveaux enregistrements. Ces durées sont des hypothèses à faire valider par un juriste.
- **Effacer une carte retire sa protection contre la réimpression.** `AdminActions.eraseCard` : motif,
  trace sans numéro (empreinte SHA-256 de la clé), refus si l'admin est le dernier opérateur. Les
  journaux déjà écrits restent jusqu'à leur échéance.
- Export complet : `OrganisationExport` (JSON, admin seul, trace écrite **avant** la lecture, codes
  d'invitation masqués).
- Départ d'un membre : « Mon compte » (sauf admin) ou suppression par un admin. L'email est retiré de la
  fiche ; le nom reste réservé jusqu'à l'échéance. Après une suppression par un admin, le compte
  Firebase Auth reste à retirer dans la console (pas de Cloud Functions).
- PDF privés : dossier `pdf/` (`PrivatePdfs`), effacés quand le lot est confirmé ou annulé ; au
  démarrage, seul le PDF du brouillon en cours est gardé. Android ne sauvegarde ni ne transfère
  aucune donnée de l'app (`allowBackup`, `data_extraction_rules.xml`).
- Rapport OCR : **sans nom par défaut** (`ocr_report.dart`) ; les noms exigent un choix explicite.
- Transparence : mention accessible par l'icône « Traçabilité » du menu, jamais imposée pendant le
  travail (`traceability_notice.dart`).

## 🧭 Panneau admin (`AdminScreen`, `lib/screens/admin_screen.dart`)

Onglets (8) : **Tableau de bord** (StreamBuilder Firestore sur `members`, les lots confirmés et
`duplication_events` pour les KPIs/top classeurs, et sur `activity_feed` pour l'activité récente),
**Utilisateurs** (StreamBuilder Firestore sur `members`, blocage/déblocage, choix du rôle parmi
`admin`/`imprimerie`/`user`, suppression logique via `status: 'deleted'`, remise a zero des
compteurs `stats`), **Invitations** (créer, partager, annuler), **Contrôle** (approbation des réimpressions, sorties à vérifier), **Historique** (impressions par matricule ou par opérateur, lues
sur le serveur ; effacement d'une carte), **Données** (durées de conservation, export), **Rapports** (rapports d'audit et finaux, lecture, partage), **Journal**
(historique local par appareil, via `DatabaseService.logs`, non synchronisé Firestore).

## 🎓 Impression groupée (étudiants, sans compte)

`GroupPrintScreen`, ouvert depuis l'écran de connexion, ne touche ni Firebase Auth ni Firestore :
tout reste sur le téléphone du responsable du groupe (souvent 7 à 10 étudiants).

1. **Collecte** : le responsable ajoute les photos ou PDF reçus de ses camarades
   (`FileService.pickCardFiles`). Les doublons (même empreinte SHA-256) sont écartés.
2. **Péage** : `GroupPrintPricing.pricePerCardFcfa` = **125 FCFA par carte** (7 cartes = 875 FCFA).
   `startPayment()` fige la liste et le montant ; un refus ou une annulation (`cancelPayment()`)
   rend la liste modifiable.
3. **PDF** : `GroupPrintOrder.canDeliverPdf` n'est vrai qu'à l'état `payee`, atteint par
   `markPaid()` pour **exactement** le montant dû. L'écran ne génère le PDF
   (`PdfService.generateCardGridPdf`, mention de la commande et du reçu dans les propriétés) qu'à ce
   moment, puis propose « Enregistrer le PDF » ou « Envoyer à l'imprimerie » (partage).
4. **Reçu gardé** : juste après le paiement, le PDF et son reçu sont écrits par
   `GroupPrintReceiptStore` dans `impression_groupee/` du dossier privé (hors du dossier `pdf/`
   nettoyé par `PrivatePdfs.sweep`). En revenant sur l'écran, le groupe retrouve ses PDF payés
   (« PDF déjà payés sur ce téléphone » : enregistrer, envoyer, retirer). Les PDF contiennent des
   photos de cartes : effacés quand le groupe les retire, et au plus tard après 30 jours
   (`GroupPrintReceiptStore.keepFor`). Version web : rien n'est gardé, l'écran demande
   confirmation avant de quitter tant que le PDF n'est pas enregistré.

**Paiement : mode test uniquement.** `TestPaymentGateway` ne débite rien, n'appelle aucun réseau
et ne demande aucun compte ; l'écran affiche un bandeau « MODE TEST » et une fenêtre de
simulation (réussi / refus). Ne pas brancher de vrai fournisseur (Orange Money, Moov Money…)
sans décision explicite du propriétaire du projet. Un vrai fournisseur devra :

- confirmer le paiement **côté serveur** (webhook) avant de libérer le PDF : un contrôle dans
  l'application seule peut être contourné. Cela suppose un petit serveur ou des Cloud Functions,
  donc la sortie de la formule Spark, à décider avec le propriétaire ;
- demander le numéro de téléphone du payeur au moment du paiement seulement, sans le garder ;
- garder le reçu sur le téléphone même si la fabrication du PDF échoue après le paiement
  (aujourd'hui, un message demande alors d'enregistrer le PDF avant de quitter).

## 🛠️ Commandes utiles

```bash
flutter pub get
flutter run                      # émulateur local (voir README.md)
node outils/comptes_fictifs.mjs  # comptes fictifs dans l'émulateur
flutter test
flutter analyze --no-fatal-infos

# Production fermée jusqu'à la migration (lot 1G) : pas de publication depuis cette version

# Règles Firestore sur l'émulateur (Java requis), comptes fictifs
npm --prefix firestore_tests install
firebase emulators:exec --only firestore --project demo-card-manager "npm --prefix firestore_tests test"
```

## 📝 Règles pour les agents IA

- Avec l'émulateur, ouvrir le web par `http://localhost`, jamais `127.0.0.1` : après un rechargement,
  les connexions partiraient vers Google. L'app refuse de démarrer dans ce cas.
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
  par Firebase Auth, et les rôles/statuts par Firestore `orgs/{orgId}/members/{uid}`.
- Toute nouvelle métrique doit passer par le champ structuré `count` de `ActivityLog`, jamais
  uniquement par du texte libre dans `details`.
- Avant de modifier le flux d'authentification ou le panneau admin, relire ce fichier ; après une
  modification qui change le comportement décrit ici, mettre ce fichier à jour dans le même commit.
