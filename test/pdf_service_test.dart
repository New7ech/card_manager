// Génération du PDF avec mention de traçabilité du lot (image fictive 1x1).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cross_file/cross_file.dart';
import 'package:card_manager/core/services/pdf_service.dart';
import 'package:flutter_test/flutter_test.dart';

// PNG 1x1 pixel transparent.
const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

/// PNG uni de [width] x [height], comme une photo de carte en PNG.
Future<List<int>> _bigPng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xFF1E3A8A), ui.BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'PDF genere ; tracabilite du lot dans les proprietes, pas imprimee',
    () async {
      final dir = await Directory.systemTemp.createTemp('pdf_lot_');
      try {
        final image = await File(
          '${dir.path}/carte.png',
        ).writeAsBytes(base64Decode(_pngBase64));
        final bytes = await PdfService.generateCardGridPdf(
          List.filled(12, XFile(image.path)), // 2 pages (10 cartes par page)
          traceInfo: 'Lot lot-fictif-1 - 05/10/2026 - amina_diallo',
        );
        expect(ascii.decode(bytes.sublist(0, 4)), '%PDF');
        expect(bytes.length, greaterThan(500));
        // Titre/sujet du document (dictionnaire Info), invisibles à l'impression.
        expect(latin1.decode(bytes), contains('Lot lot-fictif-1 - 05/10/2026'));
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'grande image PNG reduite a la taille d impression, sans decodage Dart pleine resolution',
    () async {
      final dir = await Directory.systemTemp.createTemp('pdf_png_');
      try {
        final image = await File(
          '${dir.path}/photo.png',
        ).writeAsBytes(await _bigPng(4000, 2600));
        final bytes = await PdfService.generateCardGridPdf([XFile(image.path)]);
        final text = latin1.decode(bytes);
        expect(text, contains('/Width 1100'));
        expect(text, contains('/Height 715'));
        expect(text, isNot(contains('/Width 4000')));
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
}
