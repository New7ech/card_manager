import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'auth_service.dart';
import 'batch_state.dart';
import 'local_data_directory.dart';
import 'student_batch.dart';

/// Brouillon « Classer carte d'étudiant » sauvegardé sur l'appareil, pour
/// qu'un lot préparé hors ligne survive à la fermeture de l'application.
///
/// Seuls les chemins des images, les identifiants saisis et les cartes
/// retirées sont conservés : l'historique et les décisions de réimpression
/// ne le sont jamais (ils devront être revérifiés en ligne à la reprise).
class SavedStudentDraft {
  final List<String> sourcePaths;
  final List<String> identifiers;
  final List<bool> removed;

  /// Lecture automatique de chaque carte (null : rien lu, ou ancienne sauvegarde).
  final List<DetectedCard?> detected;
  final int exactDuplicatesRemoved;

  /// Lot déjà connu du serveur (null si jamais validé).
  final String? batchId;

  /// Identifiant proposé au serveur dès la première validation (clé
  /// d'idempotence) : retrouve le lot si la réponse a été perdue.
  final String pendingBatchId;

  /// Dernier état serveur connu (à resynchroniser à la reprise).
  final BatchStatus status;
  final String? pdfPath;
  final DateTime savedAt;

  /// Fichiers devenus introuvables (cache vidé) et écartés à la lecture.
  final int missingFiles;

  const SavedStudentDraft({
    required this.sourcePaths,
    required this.identifiers,
    required this.removed,
    this.detected = const [],
    required this.exactDuplicatesRemoved,
    required this.batchId,
    required this.pendingBatchId,
    required this.status,
    required this.pdfPath,
    required this.savedAt,
    this.missingFiles = 0,
  });

  /// Reconstruit le brouillon : identifiants re-saisis, historique à
  /// revérifier, cartes retirées restaurées.
  StudentBatchDraft toDraft() {
    final draft = StudentBatchDraft(
      sourcePaths: sourcePaths,
      exactDuplicatesRemoved: exactDuplicatesRemoved,
    );
    for (var i = 0; i < sourcePaths.length; i++) {
      if (i < detected.length && detected[i] != null) {
        draft.setDetected(i, detected[i]);
      }
      if (identifiers[i].isNotEmpty) draft.setIdentifier(i, identifiers[i]);
      if (removed[i]) draft.decide(i, CardDecision.retirer);
    }
    return draft;
  }
}

/// Identifiant de lot au format Firestore (20 caractères alphanumériques).
String newBatchId() {
  const chars =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  final random = Random.secure();
  return List.generate(20, (_) => chars[random.nextInt(chars.length)]).join();
}

class StudentDraftStore {
  static final Map<String, StudentDraftStore> _byAccount = {};

  /// Brouillon du compte connecté : un autre compte sur le même appareil ne
  /// le voit pas et ne peut pas l'écraser. Un écran garde cet objet pendant
  /// toute sa durée de vie, même si la session se ferme entre-temps.
  static StudentDraftStore get instance {
    final uid = AuthService.instance.currentUser?.id ?? '';
    return _byAccount.putIfAbsent(
      uid,
      () => StudentDraftStore(localDataDirectory, account: uid),
    );
  }

  /// [directory] : dossier de sauvegarde (injectable pour les tests).
  StudentDraftStore(this._directory, {String account = ''})
    : _fileName = 'brouillon_lot_etudiant_$account.json';

  final Future<Directory> Function() _directory;

  final String _fileName;

  Future<File> _file() async => File('${(await _directory()).path}/$_fileName');

  // ── Accès brut au stockage (redéfinissables, ex. stockage mémoire) ──────

  /// Écrit le contenu sérialisé (écriture atomique via un fichier temporaire).
  Future<void> writeRaw(String content) async {
    final file = await _file();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(content);
    await tmp.rename(file.path);
  }

  /// Lit le contenu sérialisé, ou `null` s'il n'existe pas.
  Future<String?> readRaw() async {
    final file = await _file();
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  Future<void> deleteRaw() async {
    final file = await _file();
    if (await file.exists()) await file.delete();
  }

  // Écritures sérialisées : deux sauvegardes rapprochées (saisie rapide) ne
  // doivent jamais se croiser ni laisser une version plus ancienne gagner.
  // Créée au premier usage, dans la zone de l'appelant.
  Future<void>? _queue;

  Future<void> _enqueue(Future<void> Function() write) {
    final previous = _queue;
    final next = previous == null ? write() : previous.then((_) => write());
    _queue = next.catchError((_) {});
    return next;
  }

  /// Sauvegarde l'état courant ; l'instantané est pris immédiatement.
  Future<void> save(
    StudentBatchDraft draft, {
    String? batchId,
    String? pendingBatchId,
    BatchStatus status = BatchStatus.brouillon,
    String? pdfPath,
  }) {
    final encoded = json.encode({
      'version': 1,
      'savedAt': DateTime.now().toIso8601String(),
      'exactDuplicatesRemoved': draft.exactDuplicatesRemoved,
      'batchId': batchId,
      'pendingBatchId': pendingBatchId,
      'status': status.value,
      'pdfPath': pdfPath,
      'cards': [
        for (final card in draft.cards)
          {
            'path': card.sourcePath,
            'identifier': card.identifierInput,
            'removed': card.isRemoved,
            if (card.detected != null)
              'detected': {
                'issuer': card.detected!.issuer,
                'period': card.detected!.period,
                'ine': card.detected!.ine,
              },
          },
      ],
    });
    return _enqueue(() => writeRaw(encoded));
  }

  /// Retourne le brouillon sauvegardé, ou `null` s'il n'y en a pas ou s'il
  /// est illisible. Les images disparues sont écartées et comptées.
  Future<SavedStudentDraft?> load() async {
    try {
      await _queue; // Attend la dernière sauvegarde en cours (null : aucune).
      final content = await readRaw();
      if (content == null) return null;
      final data = json.decode(content) as Map;
      final paths = <String>[];
      final identifiers = <String>[];
      final removed = <bool>[];
      final detected = <DetectedCard?>[];
      var missing = 0;
      for (final raw in data['cards'] as List) {
        final card = raw as Map;
        final path = card['path'] as String;
        if (!File(path).existsSync()) {
          missing++;
          continue;
        }
        paths.add(path);
        identifiers.add(card['identifier'] as String? ?? '');
        removed.add(card['removed'] == true);
        final d = card['detected'];
        detected.add(
          d is Map && d['issuer'] is String && d['ine'] is String
              ? DetectedCard(
                  issuer: d['issuer'] as String,
                  period: d['period'] as String?,
                  ine: d['ine'] as String,
                )
              : null,
        );
      }
      return SavedStudentDraft(
        sourcePaths: paths,
        identifiers: identifiers,
        removed: removed,
        detected: detected,
        exactDuplicatesRemoved:
            (data['exactDuplicatesRemoved'] as num?)?.toInt() ?? 0,
        batchId: data['batchId'] as String?,
        pendingBatchId: data['pendingBatchId'] as String? ?? newBatchId(),
        status:
            BatchStatus.tryParse(data['status'] as String?) ??
            BatchStatus.brouillon,
        pdfPath: data['pdfPath'] as String?,
        savedAt:
            DateTime.tryParse(data['savedAt'] as String? ?? '') ??
            DateTime.now(),
        missingFiles: missing,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() {
    return _enqueue(() async {
      try {
        await deleteRaw();
      } catch (_) {
        // Rien à effacer.
      }
    });
  }
}
