import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;

import 'account_identity.dart';
import 'auth_service.dart';
import 'offer.dart';
import 'org_paths.dart';
import 'role_policy.dart';

class OrganisationException implements Exception {
  final String message;

  const OrganisationException(this.message);

  @override
  String toString() => message;
}

/// Organisations et invitations. Les règles Firestore font foi. Toutes les
/// écritures sont des transactions : hors ligne, elles échouent au lieu
/// d'être envoyées plus tard.
class OrganisationService {
  static final OrganisationService instance = OrganisationService._();
  OrganisationService._();

  /// Un jour de marge sous les 7 jours autorisés par les règles : l'horloge
  /// de l'appareil peut avancer sur celle du serveur.
  static const inviteDays = 6;

  Future<void> _write(void Function(Transaction tx) writes) async {
    try {
      await FirebaseFirestore.instance.runTransaction(
        (tx) async => writes(tx),
        timeout: const Duration(seconds: 20),
      );
    } on FirebaseException catch (e) {
      throw OrganisationException(
        e.code == 'permission-denied'
            ? "Opération refusée. Vérifiez vos droits, l'identifiant et la "
                  "date de l'appareil."
            : 'Connexion internet requise.',
      );
    } catch (_) {
      throw const OrganisationException('Connexion internet requise.');
    }
  }

  void _addInvitation(Transaction tx, InviteCode invite, AppRole role) {
    tx.set(OrgPaths(invite.orgId).invitations.doc(invite.code), {
      'role': role.value,
      'createdByUid': FirebaseAuth.instance.currentUser?.uid,
      'createdAt': FieldValue.serverTimestamp(),
      'expiresAt': Timestamp.fromDate(
        DateTime.now().add(const Duration(days: inviteDays)),
      ),
      'usedByUid': null,
      'usedAt': null,
    });
  }

  /// Invitation dans l'organisation de la session (admin).
  Future<InviteCode> invite(AppRole role) async {
    AuthService.instance.requirePermission(AppAction.administration);
    final invite = InviteCode.generate(OrgPaths.current.orgId);
    await _write((tx) => _addInvitation(tx, invite, role));
    return invite;
  }

  /// Annule un code non utilisé de l'organisation de la session (admin).
  Future<void> cancelInvitation(String code) async {
    AuthService.instance.requirePermission(AppAction.administration);
    final ref = OrgPaths.current.invitations.doc(code);
    await _write((tx) => tx.delete(ref));
  }

  /// Offre et sa trace, à écrire dans la même transaction (règles : offerOk).
  Map<String, dynamic> _offer(Transaction tx, String orgId, Offer offer) {
    final event = OrgPaths(orgId).offerEvents.doc();
    tx.set(event, {
      ...offer.toMap(),
      'byUid': FirebaseAuth.instance.currentUser?.uid,
      'createdAt': FieldValue.serverTimestamp(),
    });
    return {...offer.toMap(), 'offerEventId': event.id};
  }

  /// Super-admin : change l'offre, sa fin, son volume, ou suspend.
  Future<void> setOffer(String orgId, Offer offer) => _write(
    (tx) => tx.update(OrgPaths(orgId).organisation, {
      ..._offer(tx, orgId, offer),
      'updatedAt': FieldValue.serverTimestamp(),
    }),
  );

  /// Cartes sorties sur la période en cours de [offer].
  Future<int> usedCards(String orgId, Offer offer) async {
    final usage = await OrgPaths(orgId).usage
        .doc(offer.usageId(DateTime.now()))
        .get(const GetOptions(source: Source.server));
    return (usage.data()?['exported'] as num? ?? 0).toInt();
  }

  /// Super-admin : crée l'organisation et l'invitation de son premier admin.
  Future<InviteCode> create({
    required String orgId,
    required String name,
    required OfferPlan plan,
  }) async {
    if (!isOrgIdValid(orgId) || name.trim().isEmpty) {
      throw const OrganisationException('Nom ou identifiant invalide.');
    }
    // Relu sur le serveur : les règles refuseraient aussi un doublon, mais
    // sans dire pourquoi.
    final DocumentSnapshot<Map<String, dynamic>> existing;
    try {
      existing = await RootPaths.organisations
          .doc(orgId)
          .get(const GetOptions(source: Source.server));
    } on FirebaseException {
      throw const OrganisationException(
        'Vérification impossible : connexion internet requise.',
      );
    }
    if (existing.exists) {
      throw const OrganisationException('Cet identifiant est déjà utilisé.');
    }
    final invite = InviteCode.generate(orgId);
    await _write((tx) {
      tx.set(OrgPaths(orgId).organisation, {
        'name': name.trim(),
        ..._offer(tx, orgId, Offer.start(plan, DateTime.now())),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      _addInvitation(tx, invite, AppRole.admin);
    });
    return invite;
  }

  /// Super-admin : nouveau code d'admin (premier code expiré ou perdu).
  Future<InviteCode> inviteAdmin(String orgId) async {
    final invite = InviteCode.generate(orgId);
    await _write((tx) => _addInvitation(tx, invite, AppRole.admin));
    return invite;
  }
}
