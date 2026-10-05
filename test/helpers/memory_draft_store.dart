import 'dart:io';

import 'package:card_manager/core/services/student_draft_store.dart';

/// Brouillon conservé en mémoire : rend les tests d'écran déterministes
/// (aucune E/S réelle pendant le temps simulé des tests de widgets).
class MemoryDraftStore extends StudentDraftStore {
  MemoryDraftStore() : super(() async => Directory.systemTemp);

  String? content;

  @override
  Future<void> writeRaw(String value) async => content = value;

  @override
  Future<String?> readRaw() async => content;

  @override
  Future<void> deleteRaw() async => content = null;
}
