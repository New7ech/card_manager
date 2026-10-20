// Identifiant unique d'une carte d'étudiant : clé de l'historique central
// `cards/{key}`. Jamais le nom + prénom (homonymes, fautes d'OCR).
//
// Par défaut, l'identifiant est l'EMPREINTE du fichier image (SHA-256),
// calculée automatiquement : réimprimer le même fichier est détecté sans
// aucune saisie. Un matricule saisi (facultatif) la remplace et reste plus
// fiable : une carte re-photographiée change d'empreinte.
//
// Mieux encore : l'INE lu automatiquement sur la carte (type `ine`), combiné
// à l'émetteur et à la période de validité (voir card_text_parser.dart).

enum CardIdType {
  matricule('matricule', 'Matricule'),
  ine('ine', 'INE'),
  qr('qr', 'QR code'),
  barcode('barcode', 'Code-barres'),
  empreinte('empreinte', 'Empreinte image');

  final String value;
  final String label;

  const CardIdType(this.value, this.label);

  static CardIdType? tryParse(String? raw) {
    for (final type in CardIdType.values) {
      if (type.value == raw) return type;
    }
    return null;
  }
}

class CardIdentifier {
  final CardIdType type;

  /// Valeur normalisée (majuscules, sans espaces).
  final String value;

  const CardIdentifier._(this.type, this.value);

  // Lettres, chiffres et séparateurs courants d'un matricule ; 3 à 32 caractères.
  static final RegExp _allowed = RegExp(r'^[A-Z0-9][A-Z0-9./-]{2,31}$');

  /// Normalise une saisie : majuscules, suppression des espaces.
  static String normalize(String raw) =>
      raw.toUpperCase().replaceAll(RegExp(r'\s+'), '');

  /// Analyse une saisie. Retourne un message d'erreur via [onError] si invalide.
  static CardIdentifier? tryParse(
    CardIdType type,
    String raw, {
    void Function(String message)? onError,
  }) {
    final value = normalize(raw);
    if (value.isEmpty) {
      onError?.call('${type.label} obligatoire.');
      return null;
    }
    if (!_allowed.hasMatch(value)) {
      onError?.call(
        '${type.label} invalide : 3 a 32 caracteres, lettres, chiffres, '
        "'.', '/' ou '-'.",
      );
      return null;
    }
    return CardIdentifier._(type, value);
  }

  /// Identifiant automatique : empreinte SHA-256 (hexadécimal) du fichier,
  /// tronquée à 128 bits (32 caractères), largement suffisant contre les
  /// collisions accidentelles.
  factory CardIdentifier.fromFingerprint(String sha256Hex) {
    final value = sha256Hex.toUpperCase().substring(0, 32);
    return CardIdentifier._(CardIdType.empreinte, value);
  }

  /// Identifiant lu sur la carte : « EMETTEUR-PERIODE-INE »
  /// (ex. `UJKZ-2026-2027-N04811420262`). `null` si la valeur est invalide.
  static CardIdentifier? fromDetected(String value) =>
      tryParse(CardIdType.ine, value);

  /// Reconstruit l'identifiant depuis une clé `cards/{key}`.
  static CardIdentifier? fromKey(String key) {
    final separator = key.indexOf('_');
    if (separator <= 0) return null;
    final type = CardIdType.tryParse(key.substring(0, separator));
    if (type == null) return null;
    return CardIdentifier._(
      type,
      Uri.decodeComponent(key.substring(separator + 1)),
    );
  }

  bool get isAutomatic => type == CardIdType.empreinte;

  /// Libellé court pour l'interface et les rapports.
  String get label =>
      isAutomatic ? 'empreinte ${value.substring(0, 8)}' : value;

  /// Libellé d'une clé de carte (repli : la clé brute).
  static String labelOfKey(String key) => fromKey(key)?.label ?? key;

  /// Identifiant du document `cards/{key}` : type + valeur encodée
  /// (un '/' est interdit dans un identifiant de document Firestore).
  String get key => '${type.value}_${Uri.encodeComponent(value)}';

  @override
  bool operator ==(Object other) =>
      other is CardIdentifier && other.type == type && other.value == value;

  @override
  int get hashCode => Object.hash(type, value);

  @override
  String toString() => isAutomatic ? 'Carte ($label)' : '${type.label} $value';
}
