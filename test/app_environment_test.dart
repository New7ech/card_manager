// Choix de l'environnement : jamais la production par défaut.
import 'dart:io';

import 'package:card_manager/core/services/app_environment.dart';
import 'package:card_manager/core/services/local_data_directory.dart';
import 'package:card_manager/main.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/temp_directory.dart';

const _testOptions = FirebaseOptions(
  apiKey: 'cle-fictive',
  appId: '1:111:web:222',
  messagingSenderId: '111',
  projectId: 'cartes-test-fictif',
);

AppEnvironment _resolve(
  String name, {
  bool release = false,
  FirebaseOptions? options,
  bool productionOpen = AppEnvironment.productionOpen,
}) => AppEnvironment.resolve(
  name: name,
  productionOpen: productionOpen,
  releaseMode: release,
  testOptions: options,
);

Matcher _refused(String text) => throwsA(
  isA<EnvironmentException>().having(
    (e) => e.message,
    'message',
    contains(text),
  ),
);

void main() {
  test('sans option : emulateur et projet fictif', () {
    for (final env in [_resolve(''), AppEnvironment.current]) {
      expect(env.kind, EnvironmentKind.emulateur);
      expect(env.options.projectId, startsWith('demo-'));
      expect(env.googleSignInAvailable, isFalse);
      expect(env.bannerLabel, 'EMULATEUR');
    }
  });

  test('version release sans environnement refusee', () {
    expect(() => _resolve('', release: true), _refused('sans environnement'));
    expect(() => _resolve('emulateur', release: true), _refused('CARD_ENV'));
  });

  test('production : fermee tant que les donnees ne sont pas migrees', () {
    expect(
      () => _resolve('production', release: true),
      _refused('Production fermée'),
    );
  });

  test('production ouverte : par option explicite, sans bandeau', () {
    final env = _resolve('production', release: true, productionOpen: true);
    expect(env.options.projectId, AppEnvironment.productionProjectId);
    expect(env.googleSignInAvailable, isTrue);
    expect(env.bannerLabel, isNull);
  });

  test('nom inconnu ou mal ecrit refuse', () {
    for (final name in ['prod', 'Production', 'TEST', ' production']) {
      expect(() => _resolve(name), _refused('inconnu'), reason: name);
    }
  });

  test('test : configuration complete exigee', () {
    expect(() => _resolve('test'), _refused('non configuré'));
    expect(
      () => _resolve(
        'test',
        options: const FirebaseOptions(
          apiKey: '',
          appId: 'a',
          messagingSenderId: 'b',
          projectId: 'c',
        ),
      ),
      _refused('non configuré'),
    );
    final env = _resolve('test', release: true, options: _testOptions);
    expect(env.options.projectId, 'cartes-test-fictif');
    expect(env.bannerLabel, 'TEST');
  });

  test('test pointant vers la production refuse', () {
    for (final (project, sender) in [
      (AppEnvironment.productionProjectId, '111'),
      ('autre-projet', '989817367971'),
    ]) {
      expect(
        () => _resolve(
          'test',
          options: FirebaseOptions(
            apiKey: 'a',
            appId: 'b',
            messagingSenderId: sender,
            projectId: project,
          ),
        ),
        _refused('production'),
      );
    }
  });

  test('donnees locales separees hors production', () async {
    final base = await Directory.systemTemp.createTemp('env_');
    addTearDown(() => deleteTempDirectory(base));
    final prod = await localDataDirectoryFor(base, EnvironmentKind.production);
    final test = await localDataDirectoryFor(base, EnvironmentKind.test);
    expect(prod.path, base.path);
    expect(test.path, isNot(base.path));
    expect(test.existsSync(), isTrue);
  });

  test('le projet de production n\'est cite que dans les fichiers prevus', () {
    const allowed = {
      'lib/firebase_options.dart',
      'lib/core/services/app_environment.dart',
    };
    final found = {
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            (f.readAsStringSync().contains(
                  AppEnvironment.productionProjectId,
                ) ||
                f.readAsStringSync().contains('DefaultFirebaseOptions')))
          f.path.replaceAll(r'\', '/'),
    };
    expect(found, allowed);
    // Ce fichier initialiserait Firebase avant l'application, quel que soit
    // l'environnement demandé.
    expect(File('android/app/google-services.json').existsSync(), isFalse);
  });

  testWidgets('bandeau visible hors production seulement', (tester) async {
    Future<void> pump(String? label) => tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: EnvironmentBanner(label: label, child: const Text('contenu')),
      ),
    );
    await pump('TEST');
    expect(tester.widget<Banner>(find.byType(Banner)).message, 'TEST');
    await pump(null);
    expect(find.byType(Banner), findsNothing);
    expect(find.text('contenu'), findsOneWidget);
  });

  testWidgets('configuration invalide : message affiche', (tester) async {
    await tester.pumpWidget(const EnvironmentErrorApp(message: 'raison'));
    expect(find.textContaining('raison'), findsOneWidget);
  });

  test('web : emulateur uniquement depuis localhost', () {
    String? problem(EnvironmentKind kind, String url) =>
        AppEnvironment.webAddressProblem(kind, Uri.parse(url));
    const emulator = EnvironmentKind.emulateur;
    expect(problem(emulator, 'http://localhost:8123/'), isNull);
    expect(problem(emulator, 'http://127.0.0.1:8123/'), isNotNull);
    expect(
      problem(EnvironmentKind.test, 'https://essai.exemple.test/'),
      isNull,
    );
  });
}
