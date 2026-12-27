// Identifiants de compte et d'invitation (Dart pur). Les mêmes formats sont
// imposés par firestore.rules.
import 'dart:math';

final RegExp _orgIdRegExp = RegExp(r'^[a-z0-9][a-z0-9-]{1,28}[a-z0-9]$');
// Un point au début, à la fin ou doublé rendrait l'adresse technique invalide.
final RegExp _usernameRegExp = RegExp(r'^[a-z0-9]+([._-][a-z0-9]+)*$');
final RegExp _emailRegExp = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
final RegExp _passwordRegExp = RegExp(r'^(?=.*[A-Z])(?=.*\d).{8,}$');

const String _technicalDomain = 'cardmanager.internal';

bool isOrgIdValid(String orgId) => _orgIdRegExp.hasMatch(orgId);

String normalizeUsername(String raw) => raw.trim().toLowerCase();

/// Message d'erreur, ou `null` si [raw] convient.
String? usernameError(String raw) {
  final name = normalizeUsername(raw);
  if (name.length < 3 || name.length > 30) {
    return 'De 3 à 30 caractères.';
  }
  return _usernameRegExp.hasMatch(name)
      ? null
      : "Lettres sans accent, chiffres, et '.', '_' ou '-' entre eux.";
}

bool isEmailValid(String email) =>
    _emailRegExp.hasMatch(email.trim()) && !isTechnicalEmail(email.trim());

String? passwordError(String password) => _passwordRegExp.hasMatch(password)
    ? null
    : 'Le mot de passe doit faire au moins 8 caractères et contenir au moins '
          '1 majuscule et 1 chiffre.';

/// Adresse d'un compte sans email : ne reçoit aucun message. L'organisation
/// en fait partie, donc deux organisations peuvent avoir le même nom.
String technicalEmail({required String orgId, required String username}) =>
    '${normalizeUsername(username)}@$orgId.$_technicalDomain';

bool isTechnicalEmail(String? email) =>
    email != null && email.toLowerCase().endsWith('.$_technicalDomain');

/// Organisation contenue dans une adresse technique, sinon `null`.
String? orgIdOfTechnicalEmail(String? email) {
  if (!isTechnicalEmail(email)) return null;
  final domain = email!.toLowerCase().split('@').last;
  return domain.substring(0, domain.length - _technicalDomain.length - 1);
}

/// Adresse de connexion : l'email saisi, ou le nom dans l'organisation.
/// `null` si la saisie est incomplète ou invalide.
String? loginEmail({required String identifier, required String orgId}) {
  final id = identifier.trim();
  if (id.contains('@')) return isEmailValid(id) ? id : null;
  final org = orgId.trim().toLowerCase();
  if (usernameError(id) != null || !isOrgIdValid(org)) return null;
  return technicalEmail(orgId: org, username: id);
}

/// Invitation à partager : `imprimerie-fictive/ABCD-EFGH-2345`.
class InviteCode {
  final String orgId;

  /// 12 caractères, identifiant du document `invitations/{code}`.
  final String code;

  const InviteCode({required this.orgId, required this.code});

  /// Sans I, O, 0 ni 1, faciles à confondre.
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static final _codeRegExp = RegExp(r'^[A-HJ-NP-Z2-9]{12}$');

  factory InviteCode.generate(String orgId) {
    final random = Random.secure();
    return InviteCode(
      orgId: orgId,
      code: List.generate(
        12,
        (_) => _alphabet[random.nextInt(_alphabet.length)],
      ).join(),
    );
  }

  static InviteCode? tryParse(String raw) {
    final parts = raw.replaceAll(RegExp(r'\s'), '').split('/');
    if (parts.length != 2) return null;
    final orgId = parts[0].toLowerCase();
    final code = parts[1].replaceAll('-', '').toUpperCase();
    if (!isOrgIdValid(orgId) || !_codeRegExp.hasMatch(code)) return null;
    return InviteCode(orgId: orgId, code: code);
  }

  @override
  String toString() =>
      '$orgId/${code.substring(0, 4)}-${code.substring(4, 8)}-${code.substring(8)}';
}
