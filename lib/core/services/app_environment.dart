import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../../firebase_options.dart';

/// Base Firebase utilisée par cette version de l'application.
enum EnvironmentKind { emulateur, test, production }

/// Configuration incomplète ou incohérente : l'application ne démarre pas.
class EnvironmentException implements Exception {
  final String message;

  const EnvironmentException(this.message);

  @override
  String toString() => message;
}

/// Environnement choisi à la compilation :
///
///     --dart-define=CARD_ENV=emulateur|test|production
///
/// Sans option, c'est l'émulateur local : la production n'est JAMAIS choisie
/// par défaut. android/app/build.gradle.kts lit la même option pour séparer
/// les applications installées.
class AppEnvironment {
  final EnvironmentKind kind;
  final FirebaseOptions options;

  /// `null` : connexion Google non proposée.
  final String? googleServerClientId;

  /// Adresse de l'émulateur ; `null` = localhost (ou 10.0.2.2, traduit par
  /// FlutterFire sur Android).
  final String? emulatorHost;

  const AppEnvironment({
    required this.kind,
    required this.options,
    this.googleServerClientId,
    this.emulatorHost,
  });

  static const productionProjectId = 'gestioncarte-8c596';

  /// Cette version range les données par organisation ; la base de production
  /// actuelle n'a pas cette structure. À ouvrir seulement à la bascule vers le
  /// nouveau projet Firebase (docs/EXPLOITATION.md).
  static const productionOpen = false;

  /// Projet fictif : le préfixe « demo- » interdit aux outils Firebase tout
  /// accès à un vrai projet.
  static const emulatorProjectId = 'demo-card-manager';

  static const authEmulatorPort = 9099;
  static const firestoreEmulatorPort = 8080;

  static const _productionGoogleClientId =
      '989817367971-s74c0ocl93qssguq25hhgtv2gu9flibh.apps.googleusercontent.com';

  static const _definedName = String.fromEnvironment('CARD_ENV');

  static AppEnvironment? _current;

  /// Environnement de cette version. Lève [EnvironmentException] si la
  /// configuration est invalide.
  static AppEnvironment get current => _current ??= resolve(
    name: _definedName,
    releaseMode: kReleaseMode,
    emulatorHost: const String.fromEnvironment('EMULATOR_HOST'),
    testOptions: const FirebaseOptions(
      apiKey: String.fromEnvironment('FIREBASE_API_KEY'),
      appId: String.fromEnvironment('FIREBASE_APP_ID'),
      messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID'),
      projectId: String.fromEnvironment('FIREBASE_PROJECT_ID'),
    ),
    testAuthDomain: const String.fromEnvironment('FIREBASE_AUTH_DOMAIN'),
    testGoogleClientId: const String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID'),
  );

  @visibleForTesting
  static AppEnvironment resolve({
    required String name,
    required bool releaseMode,
    String emulatorHost = '',
    FirebaseOptions? testOptions,
    String testAuthDomain = '',
    String testGoogleClientId = '',
    bool productionOpen = AppEnvironment.productionOpen,
  }) {
    switch (name) {
      case '' || 'emulateur':
        if (releaseMode) {
          throw const EnvironmentException(
            'Version diffusable compilée sans environnement. '
            'Ajoutez --dart-define=CARD_ENV=test ou production.',
          );
        }
        return AppEnvironment(
          kind: EnvironmentKind.emulateur,
          options: const FirebaseOptions(
            apiKey: 'cle-fictive-emulateur',
            appId: '1:000000000000:web:0000000000000000000000',
            messagingSenderId: '000000000000',
            projectId: emulatorProjectId,
          ),
          emulatorHost: emulatorHost.isEmpty ? null : emulatorHost,
        );
      case 'test':
        final o = testOptions;
        if (o == null ||
            [
              o.apiKey,
              o.appId,
              o.messagingSenderId,
              o.projectId,
            ].any((v) => v.isEmpty)) {
          throw const EnvironmentException(
            'Projet Firebase de test non configuré. '
            'Voir config/test.exemple.json.',
          );
        }
        if (o.projectId == productionProjectId ||
            o.messagingSenderId ==
                DefaultFirebaseOptions.android.messagingSenderId) {
          throw const EnvironmentException(
            "L'environnement de test pointe vers la production.",
          );
        }
        return AppEnvironment(
          kind: EnvironmentKind.test,
          options: FirebaseOptions(
            apiKey: o.apiKey,
            appId: o.appId,
            messagingSenderId: o.messagingSenderId,
            projectId: o.projectId,
            authDomain: testAuthDomain.isEmpty ? null : testAuthDomain,
          ),
          googleServerClientId: testGoogleClientId.isEmpty
              ? null
              : testGoogleClientId,
        );
      case 'production':
        if (!productionOpen) {
          throw const EnvironmentException(
            'Production fermée : les données doivent d\'abord être migrées '
            'vers les organisations (lot 1G).',
          );
        }
        return AppEnvironment(
          kind: EnvironmentKind.production,
          options: DefaultFirebaseOptions.currentPlatform,
          googleServerClientId: _productionGoogleClientId,
        );
      default:
        throw EnvironmentException(
          'Environnement inconnu : « $name ». '
          'Valeurs possibles : emulateur, test, production.',
        );
    }
  }

  bool get isProduction => kind == EnvironmentKind.production;

  bool get googleSignInAvailable => googleServerClientId != null;

  /// Bandeau affiché hors production ; `null` en production.
  String? get bannerLabel => switch (kind) {
    EnvironmentKind.emulateur => 'EMULATEUR',
    EnvironmentKind.test => 'TEST',
    EnvironmentKind.production => null,
  };

  /// Sur le web, FlutterFire ne se reconnecte à l'émulateur après un
  /// rechargement que depuis `localhost`. Avec une autre adresse, les
  /// connexions partiraient, sans avertissement, vers les serveurs de Google.
  static String? webAddressProblem(EnvironmentKind kind, Uri page) =>
      kind != EnvironmentKind.emulateur || page.host == 'localhost'
      ? null
      : 'Avec l\'émulateur, ouvrez cette page par http://localhost et non '
            'par ${page.host}.';

  /// Initialise Firebase pour cet environnement, avant tout autre accès.
  Future<void> initializeFirebase() async {
    final problem = kIsWeb ? webAddressProblem(kind, Uri.base) : null;
    if (problem != null) throw EnvironmentException(problem);
    final app = await Firebase.initializeApp(options: options);
    // Une configuration native (google-services.json réintroduit) pourrait
    // avoir initialisé un autre projet avant Dart.
    if (app.options.projectId != options.projectId) {
      throw EnvironmentException(
        'Projet Firebase inattendu : ${app.options.projectId}.',
      );
    }
    if (kind != EnvironmentKind.emulateur) return;

    final host = emulatorHost ?? 'localhost';
    final mapHost = emulatorHost == null;
    FirebaseFirestore.instance.useFirestoreEmulator(
      host,
      firestoreEmulatorPort,
      automaticHostMapping: mapHost,
    );
    await FirebaseAuth.instance.useAuthEmulator(
      host,
      authEmulatorPort,
      automaticHostMapping: mapHost,
    );
  }
}
