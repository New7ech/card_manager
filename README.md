# Card Manager

Application Flutter interne pour scanner, classer, dédupliquer et imprimer des
cartes physiques, notamment des cartes d'étudiants.

Les fonctionnalités principales sont :

- classement d'images en planche PDF A4, avec détection des doublons ;
- nettoyage des doublons dans un dossier ;
- duplication d'une carte pour impression ;
- lecture OCR de PDF de cartes sur Android ;
- comptes, rôles et statistiques partagées via Firebase ;
- notifications Telegram optionnelles.

## Documentation d'exploitation

Avant une démonstration, une recette ou une mise à jour de l'application,
consulter [le guide de tests et de mise à jour](docs/MISE_A_JOUR_ET_TESTS.md).
Il décrit les données fictives à préparer, les vérifications à réaliser, la
génération d'un APK signé et la diffusion aux utilisateurs.

## Commandes utiles

```powershell
flutter pub get
flutter analyze
flutter test
flutter run
flutter build apk --release
```
Publie les règles, si ce n'est pas déjà fait : firebase deploy --only firestore:rules,firestore:indexes.
Recompile : flutter build apk --release.
Installe le nouveau app-release.apk sur les téléphones.

installation sur pc

Option 1 — Dans Chrome (déjà prête, rien à installer)
D'après flutter doctor, Chrome est détecté sur ton PC. Dans le dossier du projet :


flutter pub get
flutter run -d chrome
Pour en faire une vraie installation, utilisable sans VS Code :


flutter build web --release
Le site est généré dans build\web. Il faut ensuite l'héberger, par exemple avec firebase deploy --only hosting, mais Hosting n'est pas encore configuré dans firebase.json.

Option 2 — Application Windows (.exe)
Le dossier windows/ et la configuration Firebase pour Windows existent déjà. En revanche, le bureau Windows est désactivé dans ton Flutter et Visual Studio n'est pas installé.

Installe Visual Studio 2022 Community (pas VS Code) en cochant la charge de travail « Développement Desktop en C++ ».
Active la cible Windows :

flutter config --enable-windows-desktop
flutter doctor
La ligne « Visual Studio » doit apparaître avec un ✓.
Lance ou compile l'application :

flutter run -d windows
flutter build windows --release
L'exécutable est créé dans build\windows\x64\runner\Release\card_manager.exe. Copie tout le dossier Release, pas seulement le .exe.