import 'dart:async';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'app_environment.dart';
import 'org_paths.dart';

/// Version affichée dans les rapports, égale à celle de pubspec.yaml
/// (contrôlée par test/crash_reporter_test.dart).
const String appVersion = '1.0.0+1';

/// Erreur imprévue, réduite à ce qui ne peut contenir aucune donnée
/// personnelle : son type et les lignes de code traversées. Le MESSAGE n'est
/// jamais repris, car il peut contenir un numéro de carte ou un nom.
@immutable
class CrashReport {
  final String type;

  /// Code technique d'une erreur Firebase (« permission-denied »), ou vide.
  final String code;
  final String stack;

  const CrashReport._(this.type, this.code, this.stack);

  static const maxFrames = 12;
  static final _location = RegExp(
    r'(?:^|[\s(])((?:package:|dart:[a-z_-]+/)[A-Za-z0-9_./-]+(?::\d+){0,2})',
  );
  static final _code = RegExp(r'^[a-z][a-z-]{1,40}$');

  factory CrashReport.from(Object error, StackTrace? stack) {
    // Seul l'emplacement est gardé, jamais la ligne entière : elle peut
    // contenir un chemin de fichier avec le nom de l'utilisateur.
    final frames = [
      for (final line in '${stack ?? ''}'.split('\n'))
        ?_location.firstMatch(line)?.group(1),
    ];
    final code = error is FirebaseException ? error.code : '';
    final text = frames.take(maxFrames).join('\n');
    final type = '${error.runtimeType}';
    return CrashReport._(
      type.length > 100 ? type.substring(0, 100) : type,
      _code.hasMatch(code) ? code : '',
      text.length > 2000 ? text.substring(0, 2000) : text,
    );
  }

  /// Dix rapports différents par compte et par jour au plus ; la même erreur
  /// répétée garde la même place et n'est envoyée qu'une fois.
  int get slot =>
      '$type|$code|$stack'.codeUnits.fold(7, (h, c) => (h * 31 + c) % 9973) %
      10;

  String documentId(String uid, DateTime now) =>
      '${uid}_${now.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay}_$slot';

  Map<String, dynamic> toMap(DateTime now) => {
    'type': type,
    'code': code,
    'stack': stack,
    'version': appVersion,
    'environment': AppEnvironment.current.kind.name,
    'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
    'slot': slot,
    'createdAt': FieldValue.serverTimestamp(),
    'expireAt': Timestamp.fromDate(now.add(const Duration(days: 90))),
  };
}

/// Envoie les erreurs imprévues de l'app au super-admin (`crash_reports`).
/// Les plantages d'Android lui-même (code natif, mémoire) ne passent pas ici.
class CrashReporter {
  CrashReporter._();

  static final instance = CrashReporter._();

  /// Erreurs survenues avant la connexion : envoyées dès qu'un compte est là.
  final List<CrashReport> _pending = [];
  String? _uid;

  @visibleForTesting
  Future<void> Function(String uid, CrashReport report) send = _write;

  void start(Stream<String?> accounts) {
    final present = FlutterError.onError;
    FlutterError.onError = (details) {
      present?.call(details);
      record(details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Erreur imprévue : ${error.runtimeType}');
      record(error, stack);
      return !kDebugMode; // En développement, l'erreur reste affichée.
    };
    accounts.listen(useAccount, onError: (_) {});
  }

  void useAccount(String? uid) {
    _uid = uid;
    if (uid == null) return;
    final waiting = [..._pending];
    _pending.clear();
    for (final report in waiting) {
      _send(uid, report);
    }
  }

  void record(Object error, StackTrace? stack) {
    final report = CrashReport.from(error, stack);
    final uid = _uid;
    if (uid != null) {
      _send(uid, report);
    } else if (_pending.length < 5) {
      _pending.add(report);
    }
  }

  // Un rapport perdu ne doit jamais provoquer une autre erreur.
  void _send(String uid, CrashReport report) =>
      unawaited(Future.sync(() => send(uid, report)).catchError((Object _) {}));

  static Future<void> _write(String uid, CrashReport report) {
    final now = DateTime.now();
    return RootPaths.crashReports
        .doc(report.documentId(uid, now))
        .set(report.toMap(now));
  }
}
