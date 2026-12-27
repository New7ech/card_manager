import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'local_data_directory.dart';

/// Dernière organisation ouverte sur cet appareil : évite de la ressaisir à la
/// connexion. Simple confort, donc jamais bloquant. Rien sur le web.
class LastOrganisation {
  LastOrganisation._();

  static Future<File> _file() async =>
      File('${(await localDataDirectory()).path}/derniere_organisation.txt');

  static Future<String> read() async {
    if (kIsWeb) return '';
    try {
      final file = await _file();
      return await file.exists() ? (await file.readAsString()).trim() : '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> save(String orgId) async {
    if (kIsWeb) return;
    try {
      await (await _file()).writeAsString(orgId);
    } catch (_) {
      // Champ à ressaisir la prochaine fois.
    }
  }
}
