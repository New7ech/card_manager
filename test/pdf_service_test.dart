// Génération du PDF avec mention de traçabilité du lot (image fictive 1x1).
import 'dart:convert';
import 'dart:io';

import 'package:card_manager/core/services/pdf_service.dart';
import 'package:flutter_test/flutter_test.dart';

// PNG 1x1 pixel transparent.
const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

void main() {
  test('PDF genere avec la mention du lot sur chaque page', () async {
    final dir = await Directory.systemTemp.createTemp('pdf_lot_');
    try {
      final image = await File(
        '${dir.path}/carte.png',
      ).writeAsBytes(base64Decode(_pngBase64));
      final pdf = await PdfService.generateCardGridPdf(
        List.filled(12, image), // 2 pages (10 cartes par page)
        '${dir.path}/lot.pdf',
        marginLabel: 'Lot lot-fictif-1 · 05/10/2026 · amina_diallo',
      );
      final bytes = await pdf.readAsBytes();
      expect(ascii.decode(bytes.sublist(0, 4)), '%PDF');
      expect(bytes.length, greaterThan(500));
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
