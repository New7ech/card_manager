import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'app_environment.dart';

/// Dossier privé des journaux et brouillons. En production, l'emplacement est
/// inchangé ; ailleurs, un sous-dossier évite de mélanger des données fictives
/// et réelles sur un même ordinateur (Android sépare déjà les applications).
Future<Directory> localDataDirectory() async => localDataDirectoryFor(
  await getApplicationSupportDirectory(),
  AppEnvironment.current.kind,
);

Future<Directory> localDataDirectoryFor(
  Directory base,
  EnvironmentKind kind,
) async {
  if (kind == EnvironmentKind.production) return base;
  return Directory('${base.path}/${kind.name}').create(recursive: true);
}
