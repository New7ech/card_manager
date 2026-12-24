import 'dart:io';

/// Supprime un dossier temporaire de test. Sous Windows, un fichier image
/// encore en cours de lecture bloque la suppression quelques instants : on
/// réessaie pendant 2 secondes au plus, puis l'erreur est remontée.
Future<void> deleteTempDirectory(Directory directory) async {
  for (var attempt = 0; ; attempt++) {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt >= 20) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}
