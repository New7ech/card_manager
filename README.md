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