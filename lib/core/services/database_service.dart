import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'local_data_directory.dart';

/// Profil applicatif léger (source de vérité : Firebase Auth + Firestore
/// `orgs/{orgId}/members/{uid}`). Aucun mot de passe n'est stocké localement.
class User {
  final String id;
  final String username;
  final String role; // 'admin' | 'imprimerie' | 'user' ; vide = aucun accès
  final String status; // 'active' | 'blocked' | 'deleted'
  final DateTime createdAt;
  final String orgId;

  User({
    required this.id,
    required this.username,
    required this.role,
    required this.status,
    required this.createdAt,
    this.orgId = '',
  });
}

class ActivityLog {
  final DateTime timestamp;
  final String username;
  final String action;
  final String details;
  final int? count;

  ActivityLog({
    required this.timestamp,
    required this.username,
    required this.action,
    required this.details,
    this.count,
  });

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'username': username,
    'action': action,
    'details': details,
    'count': count,
  };

  factory ActivityLog.fromJson(Map<String, dynamic> json) => ActivityLog(
    timestamp: DateTime.parse(json['timestamp']),
    username: json['username'],
    action: json['action'],
    details: json['details'],
    count: json['count'] is int ? json['count'] as int : null,
  );
}

class ActivityStats {
  int totalClassement;
  int totalDuplication;
  int totalOcr;
  Map<String, int> classementParUtilisateur;

  ActivityStats({
    this.totalClassement = 0,
    this.totalDuplication = 0,
    this.totalOcr = 0,
    Map<String, int>? classementParUtilisateur,
  }) : classementParUtilisateur = classementParUtilisateur ?? {};

  void record(String username, String action, int count) {
    switch (action) {
      case 'Classement':
        totalClassement += count;
        classementParUtilisateur.update(
          username,
          (value) => value + count,
          ifAbsent: () => count,
        );
        break;
      case 'Duplication':
        totalDuplication += count;
        break;
      case 'OCR':
        totalOcr += count;
        break;
    }
  }

  Map<String, dynamic> toJson() => {
    'totalClassement': totalClassement,
    'totalDuplication': totalDuplication,
    'totalOcr': totalOcr,
    'classementParUtilisateur': classementParUtilisateur,
  };

  factory ActivityStats.fromJson(Map<String, dynamic> json) {
    final rawClassementParUtilisateur = json['classementParUtilisateur'];
    final classementParUtilisateur = <String, int>{};

    if (rawClassementParUtilisateur is Map) {
      rawClassementParUtilisateur.forEach((key, value) {
        classementParUtilisateur[key.toString()] = _readInt(value);
      });
    }

    return ActivityStats(
      totalClassement: _readInt(json['totalClassement']),
      totalDuplication: _readInt(json['totalDuplication']),
      totalOcr: _readInt(json['totalOcr']),
      classementParUtilisateur: classementParUtilisateur,
    );
  }

  factory ActivityStats.fromLogs(Iterable<ActivityLog> logs) {
    final stats = ActivityStats();
    for (final log in logs) {
      final count = log.count;
      if (count != null) {
        stats.record(log.username, log.action, count);
      }
    }
    return stats;
  }

  static int _readInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class DatabaseService {
  static final DatabaseService instance = DatabaseService._internal(
    localDataDirectory,
  );
  DatabaseService._internal(this._directory);

  /// Réservé aux tests : base locale dans un dossier donné.
  DatabaseService.withDirectory(Directory directory)
    : _directory = (() async => directory);

  final Future<Directory> Function() _directory;

  List<ActivityLog> _logs = [];
  ActivityStats stats = ActivityStats();
  bool _isInitialized = false;

  /// Journal de l'organisation ouverte : `app_db_{orgId}.json`. Le fichier
  /// sans suffixe est celui des versions antérieures aux organisations.
  String _fileName = 'app_db.json';

  /// Ouvre le journal de [orgId] : deux organisations utilisées sur le même
  /// appareil ne voient jamais le journal l'une de l'autre.
  Future<void> openFor(String orgId) async {
    final fileName = 'app_db_$orgId.json';
    if (_isInitialized && _fileName == fileName) return;
    _fileName = fileName;
    _isInitialized = false;
    _logs = [];
    stats = ActivityStats();
    await init();
  }

  List<ActivityLog> get logs => List.unmodifiable(_logs);

  Future<void> init() async {
    if (_isInitialized) return;
    // Version web : aucun fichier local, le journal reste en mémoire.
    if (kIsWeb) {
      _isInitialized = true;
      return;
    }
    try {
      final file = await _getDbFile(_fileName);
      if (await file.exists()) {
        final content = await file.readAsString();
        final data = json.decode(content);
        if (data['logs'] != null) {
          // Journal de l'appareil : même durée que les journaux par défaut.
          final oldest = DateTime.now().subtract(const Duration(days: 120));
          _logs = (data['logs'] as List)
              .map((x) => ActivityLog.fromJson(x))
              .where((log) => log.timestamp.isAfter(oldest))
              .toList();
        }
        if (data['stats'] is Map) {
          stats = ActivityStats.fromJson(
            Map<String, dynamic>.from(data['stats'] as Map),
          );
        } else {
          stats = ActivityStats.fromLogs(_logs);
        }
        // Anciennes versions : comptes locaux avec hachages bcrypt. Les
        // comptes sont gérés par Firebase Auth ; on réécrit le fichier sans
        // eux, en conservant le journal et les statistiques.
        if (data is Map && data.containsKey('users')) {
          await save();
        }
      }
      _isInitialized = true;
    } catch (e) {
      _isInitialized = true;
    }
  }

  Future<File> _getDbFile(String fileName) async {
    final directory = await _directory();
    return File('${directory.path}/$fileName');
  }

  Future<void> save() async {
    if (kIsWeb) return;
    // Contenu et nom figés ensemble, avant toute attente : un changement
    // d'organisation entre-temps ne peut pas les mélanger.
    final content = json.encode({
      'logs': _logs.map((l) => l.toJson()).toList(),
      'stats': stats.toJson(),
    });
    final file = await _getDbFile(_fileName);
    await file.writeAsString(content);
  }

  Future<void> logActivity(
    String username,
    String action,
    String details, {
    int? count,
  }) async {
    final log = ActivityLog(
      timestamp: DateTime.now(),
      username: username,
      action: action,
      details: details,
      count: count,
    );
    _logs.insert(0, log);

    if (count != null) {
      stats.record(username, action, count);
    }

    if (_logs.length > 2000) {
      _logs = _logs.sublist(0, 2000);
    }
    await save();
  }
}
