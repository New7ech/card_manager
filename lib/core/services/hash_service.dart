import 'package:cross_file/cross_file.dart';
import 'package:crypto/crypto.dart';

class HashService {
  static Future<String> calculateMD5(XFile file) async {
    final bytes = await file.readAsBytes();
    return md5.convert(bytes).toString();
  }

  /// Empreinte SHA-256 du fichier : identifiant automatique d'une carte
  /// d'étudiant (voir CardIdentifier.fromFingerprint).
  static Future<String> calculateSha256(XFile file) async {
    final bytes = await file.readAsBytes();
    return sha256.convert(bytes).toString();
  }

  /// Fichiers lus par [XFile] : chemin local sur Android, adresse `blob:`
  /// dans le navigateur (version web).
  /// Hash tous les fichiers en parallèle et retourne uniques + doublons.
  /// [onProgress] est appelé après chaque hash complété.
  static Future<HashResult> processDuplicates(
    List<XFile> files, {
    void Function(int done, int total)? onProgress,
  }) async {
    int done = 0;
    final total = files.length;

    final hashes = await Future.wait(
      files.map((file) async {
        final hash = await calculateMD5(file);
        done++;
        onProgress?.call(done, total);
        return (file: file, hash: hash);
      }),
    );

    final Map<String, XFile> seen = {};
    final List<XFile> uniqueFiles = [];
    final List<XFile> duplicates = [];

    for (final entry in hashes) {
      if (seen.containsKey(entry.hash)) {
        duplicates.add(entry.file);
      } else {
        seen[entry.hash] = entry.file;
        uniqueFiles.add(entry.file);
      }
    }

    return HashResult(uniqueFiles: uniqueFiles, duplicates: duplicates);
  }
}

class HashResult {
  final List<XFile> uniqueFiles;
  final List<XFile> duplicates;

  HashResult({required this.uniqueFiles, required this.duplicates});
}
