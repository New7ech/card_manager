import 'dart:io';

import 'package:card_manager/core/services/file_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('rangement_'));
  tearDown(() => root.deleteSync(recursive: true));

  File image(String name, [String content = 'x']) =>
      File('${root.path}${Platform.pathSeparator}$name')
        ..writeAsStringSync(content);

  test('cartes deja imprimees deplacees dans deja_imprimee', () async {
    final a = image('a.png');
    final result = await FileService.moveFilesToFolder(
      [a],
      targetParent: root,
      folderName: 'deja_imprimee',
    );
    expect(result.moved, 1);
    expect(a.existsSync(), isFalse);
    final moved = File(result.newPaths[a.path]!);
    expect(moved.parent.path, endsWith('deja_imprimee'));
    expect(moved.existsSync(), isTrue);
  });

  test('un fichier deja range n\'est jamais ecrase', () async {
    final first = image('a.png', 'premier');
    await FileService.moveFilesToFolder(
      [first],
      targetParent: root,
      folderName: 'deja_imprimee',
    );
    final second = image('a.png', 'second');
    final result = await FileService.moveFilesToFolder(
      [second],
      targetParent: root,
      folderName: 'deja_imprimee',
    );
    final dest = Directory(result.folderPath).listSync().whereType<File>();
    expect(dest.length, 2);
    expect(dest.map((f) => f.readAsStringSync()).toSet(), {
      'premier',
      'second',
    });
  });

  test('copie sans supprimer l\'original', () async {
    final a = image('a.png');
    final result = await FileService.moveFilesToFolder(
      [a],
      targetParent: root,
      folderName: 'deja_imprimee',
      deleteOriginal: false,
    );
    expect(result.moved, 1);
    expect(a.existsSync(), isTrue);
    expect(File(result.newPaths[a.path]!).existsSync(), isTrue);
  });
}
