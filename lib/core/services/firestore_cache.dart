import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'local_data_directory.dart';

/// Copie locale des données Firestore (utile hors ligne pendant la session).
/// Effacée à la déconnexion : le compte suivant n'y trouve rien.
class FirestoreCache {
  FirestoreCache._();

  static Future<void> _pending = Future.value();

  /// À attendre avant toute nouvelle connexion.
  static Future<void> get ready => _pending;

  static Future<File> _marker() async =>
      File('${(await localDataDirectory()).path}/cache_a_effacer');

  /// Le marqueur est posé d'abord : si l'application est fermée ou si
  /// l'effacement échoue, le prochain démarrage le termine.
  static Future<void> clearAfterLogout() => _pending = _clear();

  static Future<void> _clear() async {
    // Web : cache en mémoire seulement (persistance non activée).
    if (kIsWeb) return;
    try {
      final marker = await _marker();
      await marker.writeAsString('');
      // Ordinateur : au prochain démarrage seulement.
      if (!Platform.isAndroid && !Platform.isIOS) return;
      final db = FirebaseFirestore.instance;
      await db.terminate().timeout(const Duration(seconds: 5));
      await db.clearPersistence().timeout(const Duration(seconds: 5));
      await marker.delete();
    } catch (e) {
      debugPrint('Cache Firestore a effacer au prochain demarrage : $e');
    }
  }

  /// Au démarrage, avant toute lecture Firestore.
  static Future<void> finishPendingClear() async {
    if (kIsWeb) return;
    try {
      final marker = await _marker();
      if (!await marker.exists()) return;
      await FirebaseFirestore.instance.clearPersistence().timeout(
        const Duration(seconds: 5),
      );
      await marker.delete();
    } catch (e) {
      debugPrint('Cache Firestore non efface : $e');
    }
  }
}
