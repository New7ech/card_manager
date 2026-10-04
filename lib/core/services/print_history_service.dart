import 'package:cloud_firestore/cloud_firestore.dart';

/// État d'impression d'une carte dans l'historique central `cards/{key}`.
class PrintHistoryEntry {
  final int printCount;
  final DateTime? lastPrintedAt;
  final String lastPrintedByName;

  const PrintHistoryEntry({
    required this.printCount,
    required this.lastPrintedAt,
    required this.lastPrintedByName,
  });

  factory PrintHistoryEntry.fromFirestore(Map<String, dynamic> data) {
    final rawCount = data['printCount'];
    final rawDate = data['lastPrintedAt'];
    return PrintHistoryEntry(
      printCount: rawCount is num ? rawCount.toInt() : 0,
      lastPrintedAt: rawDate is Timestamp ? rawDate.toDate() : null,
      // Effacé après 4 mois (rétention) : seule la trace minimale reste.
      lastPrintedByName:
          data['lastPrintedByName']?.toString() ??
          'operateur non conserve (plus de 4 mois)',
    );
  }
}

/// Levée quand l'historique ne peut pas être lu sur le serveur.
/// Aucune carte ne doit alors être considérée comme « jamais imprimée ».
class HistoryUnavailableException implements Exception {
  final String message;

  const HistoryUnavailableException(this.message);

  @override
  String toString() => message;
}

/// Lecture d'un document de l'historique : `null` = carte jamais imprimée.
typedef HistoryReader = Future<Map<String, dynamic>?> Function(String key);

class PrintHistoryService {
  static final PrintHistoryService instance = PrintHistoryService._internal(
    _readFromServer,
  );

  /// Pour les tests : service branché sur un lecteur simulé.
  PrintHistoryService.withReader(this._reader);

  PrintHistoryService._internal(this._reader);

  final HistoryReader _reader;

  // Lecture forcée sur le serveur (jamais le cache local) : hors ligne,
  // Firestore lève une erreur au lieu de renvoyer un historique périmé.
  static Future<Map<String, dynamic>?> _readFromServer(String key) async {
    final snapshot = await FirebaseFirestore.instance
        .collection('cards')
        .doc(key)
        .get(const GetOptions(source: Source.server));
    return snapshot.exists ? snapshot.data() : null;
  }

  /// Interroge l'historique pour chaque clé. Retourne `null` pour une carte
  /// inédite. Échec total si une seule lecture échoue : un historique partiel
  /// ne permet pas de déclarer une carte inédite.
  Future<Map<String, PrintHistoryEntry?>> fetch(Iterable<String> keys) async {
    final uniqueKeys = keys.toSet().toList();
    try {
      final results = await Future.wait(uniqueKeys.map(_reader));
      return {
        for (var i = 0; i < uniqueKeys.length; i++)
          uniqueKeys[i]: results[i] == null
              ? null
              : PrintHistoryEntry.fromFirestore(results[i]!),
      };
    } on FirebaseException catch (e) {
      throw HistoryUnavailableException(
        e.code == 'unavailable'
            ? "Connexion requise pour verifier l'historique des impressions."
            : "Historique des impressions inaccessible (${e.code}).",
      );
    } catch (_) {
      throw const HistoryUnavailableException(
        "Historique des impressions inaccessible. Verifiez la connexion.",
      );
    }
  }
}
