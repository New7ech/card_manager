// Identifiant unique d'une carte d'étudiant : clé de l'historique central
// `cards/{key}`. Jamais le nom + prénom (homonymes, fautes d'OCR).

enum CardIdType {
  matricule('matricule', 'Matricule'),
  qr('qr', 'QR code'),
  barcode('barcode', 'Code-barres');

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

  /// Identifiant du document `cards/{key}` : type + valeur encodée
  /// (un '/' est interdit dans un identifiant de document Firestore).
  String get key => '${type.value}_${Uri.encodeComponent(value)}';

  @override
  bool operator ==(Object other) =>
      other is CardIdentifier && other.type == type && other.value == value;

  @override
  int get hashCode => Object.hash(type, value);

  @override
  String toString() => '${type.label} $value';
}
