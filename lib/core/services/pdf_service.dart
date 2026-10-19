import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:cross_file/cross_file.dart';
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
  /// Images : JPEG intégrés directement, autres formats réduits (voir
  /// [_cardImage]).
  /// PDFs   : première page rendue en image via pdfx (fallback placeholder).
  /// [traceInfo] : traçabilité du lot (lot, date, opérateur), enregistrée
  /// dans les PROPRIÉTÉS du fichier (titre/sujet) et jamais imprimée.
  /// Retourne le contenu du PDF : l'appelant l'écrit sur l'appareil ou le
  /// propose au téléchargement (version web, sans système de fichiers).
  static Future<Uint8List> generateCardGridPdf(
    List<XFile> files, {
    String? traceInfo,
  }) async {
    final pdf = pw.Document(
      title: traceInfo,
      subject: traceInfo,
      creator: 'Card Manager',
    );
    final maxPerPage = _columns * _rows;

    for (int start = 0; start < files.length; start += maxPerPage) {
      final pageFiles = files.sublist(
        start,
        (start + maxPerPage).clamp(0, files.length),
      );

      final widgets = await Future.wait(pageFiles.map((f) => _fileToWidget(f)));

      pdf.addPage(_buildPage(widgets));
    }

    return pdf.save();
  }

  static Future<pw.Widget> _fileToWidget(XFile file) async {
    // Sur le web, le chemin est une adresse `blob:` : le vrai nom est `name`.
    final name = file.name.isNotEmpty
        ? file.name
        : file.path.split(RegExp(r'[\\/]')).last;

    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      return _buildFilePlaceholder('IMAGE', name);
    }

    // Sur le web, le nom d'origine est perdu : on reconnaît aussi le contenu.
    if (FileService.isPdf(name) || _isPdfData(bytes)) {
      try {
        final imageBytes = await _renderPdfFirstPage(bytes);
        return pw.Image(await _cardImage(imageBytes), fit: pw.BoxFit.fill);
      } catch (_) {
        return _buildFilePlaceholder('PDF', name);
      }
    }

    try {
      return pw.Image(await _cardImage(bytes), fit: pw.BoxFit.fill);
    } catch (_) {
      return _buildFilePlaceholder('IMAGE', name);
    }
  }

  /// Plus grand côté d'une image sur la planche : ~300 dpi pour une carte de
  /// 90,9 mm, largement suffisant pour l'impression.
  static const int _maxImagePx = 1100;

  static bool _isJpeg(Uint8List b) =>
      b.length > 2 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;

  static bool _isPdfData(Uint8List b) =>
      b.length > 4 &&
      b[0] == 0x25 && // %PDF
      b[1] == 0x50 &&
      b[2] == 0x44 &&
      b[3] == 0x46;

  /// Image prête pour la planche.
  /// - JPEG : intégré tel quel dans le PDF, sans décodage (rapide).
  /// - Autres formats (PNG, WebP…) : la bibliothèque PDF les décoderait en
  ///   pleine résolution en Dart pur, ce qui fige le navigateur (version web)
  ///   et ralentit le téléphone. Ils sont donc décodés par le moteur
  ///   graphique (accéléré) et réduits à la taille d'impression.
  static Future<pw.ImageProvider> _cardImage(Uint8List bytes) async {
    if (_isJpeg(bytes)) return pw.MemoryImage(bytes);
    ui.Codec? codec;
    ui.Image? image;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) {
          final longest = math.max(w, h);
          if (longest <= _maxImagePx) return ui.TargetImageSize(width: w);
          final scale = _maxImagePx / longest;
          return ui.TargetImageSize(
            width: math.max(1, (w * scale).round()),
            height: math.max(1, (h * scale).round()),
          );
        },
      );
      image = (await codec.getNextFrame()).image;
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return pw.RawImage(
        bytes: rgba!.buffer.asUint8List(),
        width: image.width,
        height: image.height,
      );
    } catch (_) {
      // Format inconnu du moteur graphique : décodage Dart en dernier recours.
      return pw.MemoryImage(bytes);
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }

  /// Rend la première page d'un PDF en PNG via pdfx (pdfium natif).
  static Future<Uint8List> _renderPdfFirstPage(Uint8List data) async {
    final document = await pdfx.PdfDocument.openData(data);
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

  static pw.Page _buildPage(List<pw.Widget> widgets) {
    return pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(0),
      build: (_) => pw.Stack(
        children: List.generate(widgets.length, (index) {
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
      ),
    );
  }
}
