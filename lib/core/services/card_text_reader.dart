import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'card_text_parser.dart';

/// Lit le texte d'une carte (photo ou première page d'un PDF) par l'OCR
/// natif Android (Tesseract), puis en extrait l'INE. Hors Android : rien
/// n'est lu, l'empreinte du fichier reste l'identifiant.
class CardTextReader {
  static const _channel = MethodChannel('com.cardmanager.card_manager/ocr');

  /// `null` si rien n'a pu être lu (plateforme, fichier, OCR).
  static Future<DetectedCard?> read(String path) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final text = await _channel.invokeMethod<String>('recognizeText', {
        'path': path,
      });
      return text == null ? null : CardTextParser.parse(text);
    } catch (e) {
      debugPrint('Lecture du texte de la carte en echec : $e');
      return null;
    }
  }
}
