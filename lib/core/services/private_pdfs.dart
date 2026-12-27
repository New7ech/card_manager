import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'local_data_directory.dart';

/// PDF contenant des photos de cartes, gardés dans un dossier privé de
/// l'application le temps du travail seulement.
class PrivatePdfs {
  static final PrivatePdfs instance = PrivatePdfs(localDataDirectory);

  /// [_directory] : dossier des brouillons (injectable pour les tests).
  PrivatePdfs(this._directory);

  final Future<Directory> Function() _directory;

  // Écrits par les versions précédentes dans le dossier Documents.
  static final _legacyName = RegExp(
    r'^(lot_[A-Za-z0-9]{20}|carte_visite_\d+x)_\d+\.pdf$',
  );

  static String _nameOf(FileSystemEntity f) => f.uri.pathSegments.last;

  Future<Directory> _folder() async =>
      Directory('${(await _directory()).path}/pdf').create(recursive: true);

  Future<File> write(String name, List<int> bytes) async =>
      File('${(await _folder()).path}/$name').writeAsBytes(bytes);

  /// Ne lève jamais d'erreur : [sweep] rattrape un effacement manqué.
  Future<void> delete(String? path) async {
    if (kIsWeb || path == null) return;
    try {
      await File(path).delete();
    } catch (_) {
      // Déjà effacé, ou fichier encore ouvert.
    }
  }

  /// Lot terminé depuis un autre écran que le sien.
  Future<void> deleteForBatch(String batchId) async {
    if (kIsWeb) return;
    try {
      await for (final f in (await _folder()).list()) {
        if (_nameOf(f).startsWith('lot_${batchId}_')) await delete(f.path);
      }
    } catch (_) {
      // Rattrapé au prochain démarrage.
    }
  }

  /// Au démarrage : efface les PDF qu'aucun brouillon n'utilise plus
  /// (application fermée avant la fin, par exemple).
  Future<void> sweep() async {
    if (kIsWeb) return;
    try {
      final used = <String>{};
      await for (final f in (await _directory()).list()) {
        final name = _nameOf(f);
        if (f is! File ||
            !name.startsWith('brouillon_') ||
            !name.endsWith('.json')) {
          continue;
        }
        final path = (json.decode(await f.readAsString()) as Map)['pdfPath'];
        if (path is String) used.add(path.split(RegExp(r'[/\\]')).last);
      }
      await for (final f in (await _folder()).list()) {
        if (!used.contains(_nameOf(f))) await delete(f.path);
      }
      // Sur ordinateur, « Documents » appartient à l'utilisateur : n'y
      // toucher à rien.
      if (!Platform.isAndroid && !Platform.isIOS) return;
      await for (final f in (await getApplicationDocumentsDirectory()).list()) {
        final name = _nameOf(f);
        if (_legacyName.hasMatch(name) && !used.contains(name)) {
          await delete(f.path);
        }
      }
    } catch (e) {
      // Brouillon illisible : dans le doute, rien n'est effacé.
      debugPrint('Nettoyage des PDF impossible : $e');
    }
  }
}
