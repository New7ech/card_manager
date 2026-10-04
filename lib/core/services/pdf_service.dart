import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfx/pdfx.dart' as pdfx;

import 'file_service.dart';

class PdfService {
  static const double _a4WidthMm = 210.0;
  static const double _a4HeightMm = 297.0;

  static const double _cardWidthMm = 86.9 + 4.0; // 90.9 mm
  static const double _cardHeightMm = 54.0 + 4.0; // 58.0 mm

  static const int _columns = 2;
  static const int _rows = 5;
  static const double _spaceXMm = 14.0;
  static const double _spaceYMm = 1.0;
  static const double _ptPerMm = 2.83465;

  static double get _marginXMm {
    final gridWidth = (_columns * _cardWidthMm) + ((_columns - 1) * _spaceXMm);
    return (_a4WidthMm - gridWidth) / 2.0;
  }

  static double get _marginYMm {
    final gridHeight = (_rows * _cardHeightMm) + ((_rows - 1) * _spaceYMm);
    return (_a4HeightMm - gridHeight) / 2.0;
  }

  /// Génère un PDF en grille A4.
  /// Images : intégrées directement.
  /// PDFs   : première page rendue en image via pdfx (fallback placeholder).
  /// [marginLabel] : mention de traçabilité (lot, date, opérateur) imprimée
  /// verticalement dans l'espace entre les deux colonnes, hors des cartes.
  static Future<File> generateCardGridPdf(
    List<File> files,
    String outputFilePath, {
    String? marginLabel,
  }) async {
    final pdf = pw.Document();
    final maxPerPage = _columns * _rows;
    final pageCount = (files.length / maxPerPage).ceil();

    for (int start = 0; start < files.length; start += maxPerPage) {
      final pageFiles = files.sublist(
        start,
        (start + maxPerPage).clamp(0, files.length),
      );

      final widgets = await Future.wait(pageFiles.map((f) => _fileToWidget(f)));

      final label = marginLabel == null
          ? null
          : '$marginLabel · page ${start ~/ maxPerPage + 1}/$pageCount';
      pdf.addPage(_buildPage(widgets, label));
    }

    final out = File(outputFilePath);
    await out.writeAsBytes(await pdf.save());
    return out;
  }

  static Future<pw.Widget> _fileToWidget(File file) async {
    final name = file.path.split(RegExp(r'[\\/]')).last;

    if (FileService.isPdf(file.path)) {
      try {
        final imageBytes = await _renderPdfFirstPage(file.path);
        return pw.Image(pw.MemoryImage(imageBytes), fit: pw.BoxFit.fill);
      } catch (_) {
        return _buildFilePlaceholder('PDF', name);
      }
    }

    try {
      final bytes = await file.readAsBytes();
      return pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.fill);
    } catch (_) {
      return _buildFilePlaceholder('IMAGE', name);
    }
  }

  /// Rend la première page d'un PDF en PNG via pdfx (pdfium natif).
  static Future<Uint8List> _renderPdfFirstPage(String filePath) async {
    final document = await pdfx.PdfDocument.openFile(filePath);
    try {
      final page = await document.getPage(1);
      try {
        // Résolution 2× pour une bonne qualité sur la grille imprimée
        final rendered = await page.render(
          width: page.width * 2,
          height: page.height * 2,
          format: pdfx.PdfPageImageFormat.png,
        );
        return rendered!.bytes;
      } finally {
        await page.close();
      }
    } finally {
      await document.close();
    }
  }

  static pw.Widget _buildFilePlaceholder(String label, String filename) {
    final name = filename.toLowerCase().endsWith('.pdf')
        ? filename.substring(0, filename.length - 4)
        : filename;

    return pw.Container(
      decoration: const pw.BoxDecoration(color: PdfColors.blueGrey100),
      padding: const pw.EdgeInsets.all(8),
      child: pw.Column(
        mainAxisAlignment: pw.MainAxisAlignment.center,
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Text(
            label,
            style: pw.TextStyle(
              fontSize: 18,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blueGrey700,
            ),
          ),
          pw.SizedBox(height: 6),
          pw.Text(
            name,
            maxLines: 2,
            textAlign: pw.TextAlign.center,
            style: const pw.TextStyle(
              fontSize: 7,
              color: PdfColors.blueGrey600,
            ),
          ),
        ],
      ),
    );
  }

  static pw.Page _buildPage(List<pw.Widget> widgets, String? label) {
    final gridHeightMm = (_rows * _cardHeightMm) + ((_rows - 1) * _spaceYMm);
    return pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(0),
      build: (_) => pw.Stack(
        children: [
          if (label != null)
            pw.Positioned(
              left: (_marginXMm + _cardWidthMm) * _ptPerMm,
              top: _marginYMm * _ptPerMm,
              child: pw.SizedBox(
                width: _spaceXMm * _ptPerMm,
                height: gridHeightMm * _ptPerMm,
                child: pw.Center(
                  child: pw.Transform.rotateBox(
                    angle: math.pi / 2,
                    child: pw.Text(
                      label,
                      style: const pw.TextStyle(
                        fontSize: 6,
                        color: PdfColors.grey600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ...List.generate(widgets.length, (index) {
            final col = index % _columns;
            final row = index ~/ _columns;
            final x = _marginXMm + col * (_cardWidthMm + _spaceXMm);
            final y = _marginYMm + row * (_cardHeightMm + _spaceYMm);

            return pw.Positioned(
              left: x * _ptPerMm,
              top: y * _ptPerMm,
              child: pw.SizedBox(
                width: _cardWidthMm * _ptPerMm,
                height: _cardHeightMm * _ptPerMm,
                child: widgets[index],
              ),
            );
          }),
        ],
      ),
    );
  }
}
