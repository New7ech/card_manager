// Journal local : purge des anciens comptes locaux (hachages bcrypt) sans
// perte des journaux existants (données fictives).
import 'dart:convert';
import 'dart:io';

import 'package:card_manager/core/services/database_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('app_db_');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test(
    'ancien app_db.json : comptes locaux purges, journaux conserves',
    () async {
      final file = File('${dir.path}/app_db.json');
      await file.writeAsString(
        json.encode({
          'users': [
            {
              'id': 'admin_id_1',
              'username': 'admin',
              // Hachage fictif au format bcrypt, comme les anciennes versions.
              'passwordHash':
                  r'$2a$10$abcdefghijklmnopqrstuuFAKEHASHFAKEHASHFAKEHASHFAKE',
              'role': 'admin',
              'status': 'active',
              'createdAt': '2026-01-01T00:00:00.000',
            },
          ],
          'logs': [
            {
              'timestamp': '2026-09-01T10:00:00.000',
              'username': 'amina_diallo',
              'action': 'Classement',
              'details': 'Ancienne entree',
              'count': 4,
            },
          ],
          'stats': {'totalClassement': 4},
        }),
      );

      final db = DatabaseService.withDirectory(dir);
      await db.init();

      final content = await file.readAsString();
      expect(content, isNot(contains('passwordHash')));
      expect(content, isNot(contains('users')));
      expect(db.logs.single.details, 'Ancienne entree');
      expect(db.stats.totalClassement, 4);

      await db.logActivity(
        'amina_diallo',
        'Classement',
        'Lot confirme',
        count: 2,
      );
      final reloaded = DatabaseService.withDirectory(dir);
      await reloaded.init();
      expect(reloaded.logs, hasLength(2));
      expect(reloaded.stats.totalClassement, 6);
    },
  );

  test('fichier absent : base vide, aucune erreur', () async {
    final db = DatabaseService.withDirectory(dir);
    await db.init();
    expect(db.logs, isEmpty);
  });
}
