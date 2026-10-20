import 'card_identifier.dart';

// Lecture de l'identifiant d'une carte à partir de son texte (OCR de la photo
// ou de la page PDF). Logique pure (sans Flutter) pour être testée.
//
// Clé retenue : ÉMETTEUR + PÉRIODE + INE. L'INE seul ne suffit pas :
//  - un même étudiant a plusieurs cartes (université, abonnement SOTRACO…) ;
//  - une carte de la nouvelle année ou un abonnement renouvelé est une
//    nouvelle carte, donc une impression inédite.

/// Résultat de la lecture d'une carte.
class DetectedCard {
  /// Émetteur : `SOTRACO`, sigle d'université connu, ou `ETU` (carte
  /// d'étudiant d'une université non reconnue) / `CARTE` (autre).
  final String issuer;

  /// Période : année académique `2026-2027` ou date de délivrance
  /// `20261005` ; `null` si introuvable.
  final String? period;

  /// INE normalisé, ex. `N04811420262`.
  final String ine;

  const DetectedCard({
    required this.issuer,
    required this.period,
    required this.ine,
  });

  /// Identifiant de la carte, ou `null` sans période (impossible alors de
  /// distinguer un renouvellement d'une réimpression).
  CardIdentifier? get identifier => period == null
      ? null
      : CardIdentifier.fromDetected('$issuer-$period-$ine');
}

class CardTextParser {
  /// Universités reconnues : sigle -> mentions possibles sur la carte (en
  /// majuscules, sans accents). Une université absente donne `ETU`.
  static const universities = <String, List<String>>{
    'UJKZ': ['UJKZ', 'U.J.K.Z', 'KI-ZERBO', 'KI ZERBO'],
    'UTS': ['THOMAS SANKARA'],
    'UNZ': ['NORBERT ZONGO'],
    'UNB': ['NAZI BONI'],
  };

  // INE : « N » suivi de 11 chiffres. L'OCR confond souvent O/0 et I/L/1.
  static final _ineLabelled = RegExp(
    r'INE\s*[:.;,]?\s*(N[0-9OILS]{11})(?![0-9])',
  );
  static final _ineBare = RegExp(r'(?<![A-Z0-9])(N[0-9]{11})(?![0-9])');

  static final _academicYear = RegExp(r'(20\d{2})\s*[-/]\s*(20\d{2})');
  static final _deliveredOn = RegExp(
    r'DELIVR[A-Z]*\s*LE\s*[:.;]?\s*(\d{1,2})\s*[/.-]\s*(\d{1,2})\s*[/.-]\s*(\d{2,4})',
  );

  /// Analyse le texte d'une carte. `null` si aucun INE n'est lu.
  static DetectedCard? parse(String text) {
    final upper = _normalize(text);
    final ine = _findIne(upper);
    if (ine == null) return null;

    if (upper.contains('SOTRACO')) {
      // Abonnement : la date de délivrance distingue chaque renouvellement.
      return DetectedCard(
        issuer: 'SOTRACO',
        period: _deliveryDate(upper),
        ine: ine,
      );
    }
    return DetectedCard(
      issuer: _university(upper),
      period: _year(upper) ?? _deliveryDate(upper),
      ine: ine,
    );
  }

  static String? _findIne(String upper) {
    final labelled = _ineLabelled.firstMatch(upper);
    if (labelled != null) {
      final digits = labelled
          .group(1)!
          .substring(1)
          .replaceAll('O', '0')
          .replaceAll(RegExp('[IL]'), '1')
          .replaceAll('S', '5');
      return 'N$digits';
    }
    return _ineBare.firstMatch(upper)?.group(1);
  }

  static String _university(String upper) {
    for (final entry in universities.entries) {
      if (entry.value.any(upper.contains)) return entry.key;
    }
    return upper.contains('ETUDIANT') ? 'ETU' : 'CARTE';
  }

  /// Année académique (deux années consécutives), ex. `2026-2027`.
  static String? _year(String upper) {
    for (final m in _academicYear.allMatches(upper)) {
      final start = int.parse(m.group(1)!);
      if (int.parse(m.group(2)!) == start + 1) return '$start-${start + 1}';
    }
    return null;
  }

  /// Date de délivrance au format `AAAAMMJJ`.
  static String? _deliveryDate(String upper) {
    final m = _deliveredOn.firstMatch(upper);
    if (m == null) return null;
    final day = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    var year = int.parse(m.group(3)!);
    if (year < 100) year += 2000;
    if (day < 1 || day > 31 || month < 1 || month > 12) return null;
    return '$year${month.toString().padLeft(2, '0')}${day.toString().padLeft(2, '0')}';
  }

  /// Majuscules, sans accents, espaces simples.
  static String _normalize(String text) {
    const accents = {
      'À': 'A',
      'Â': 'A',
      'Ä': 'A',
      'É': 'E',
      'È': 'E',
      'Ê': 'E',
      'Ë': 'E',
      'Î': 'I',
      'Ï': 'I',
      'Ô': 'O',
      'Ö': 'O',
      'Ù': 'U',
      'Û': 'U',
      'Ü': 'U',
      'Ç': 'C',
    };
    final buffer = StringBuffer();
    for (final char in text.toUpperCase().split('')) {
      buffer.write(accents[char] ?? char);
    }
    return buffer.toString().replaceAll(RegExp(r'\s+'), ' ');
  }
}
