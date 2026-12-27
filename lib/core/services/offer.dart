import 'package:cloud_firestore/cloud_firestore.dart';

/// Formules proposées, avec leur volume de départ (hypothèses commerciales :
/// le super-admin peut saisir un autre nombre de cartes).
enum OfferPlan {
  decouverte('Découverte', 50, monthly: true),
  pack('Pack campagne', 1000, monthly: false),
  atelier('Atelier', 2500, monthly: true),
  etablissement('Établissement', 30000, monthly: false);

  final String label;
  final int defaultCards;

  /// Compteur remis à zéro chaque mois, sinon un total pour toute la durée.
  final bool monthly;

  const OfferPlan(this.label, this.defaultCards, {required this.monthly});

  static OfferPlan? tryParse(Object? value) =>
      values.where((p) => p.name == value).firstOrNull;
}

/// Offre d'une organisation (miroir de `offerOk` dans firestore.rules).
class Offer {
  final OfferPlan plan;
  final int quotaCards;
  final bool monthly;

  /// Compteur d'une offre au total ; un nouvel identifiant repart de zéro.
  final String quotaId;
  final DateTime endsAt;
  final bool suspended;

  const Offer({
    required this.plan,
    required this.quotaCards,
    required this.monthly,
    required this.quotaId,
    required this.endsAt,
    this.suspended = false,
  });

  /// Valeurs de départ d'une formule, pour un an.
  factory Offer.start(OfferPlan plan, DateTime now) => Offer(
    plan: plan,
    quotaCards: plan.defaultCards,
    monthly: plan.monthly,
    quotaId: newQuotaId(now),
    endsAt: DateTime(now.year + 1, now.month, now.day, 23, 59),
  );

  /// `null` : aucune offre enregistrée, donc aucun nouveau lot.
  static Offer? fromOrganisation(Map<String, dynamic>? data) {
    final plan = OfferPlan.tryParse(data?['plan']);
    final endsAt = data?['offerEndsAt'];
    if (data == null || plan == null || endsAt is! Timestamp) return null;
    return Offer(
      plan: plan,
      quotaCards: (data['quotaCards'] as num).toInt(),
      monthly: data['quotaMode'] == 'mois',
      quotaId: data['quotaId'] as String,
      endsAt: endsAt.toDate(),
      suspended: data['suspended'] == true,
    );
  }

  Map<String, dynamic> toMap() => {
    'plan': plan.name,
    'quotaCards': quotaCards,
    'quotaMode': monthly ? 'mois' : 'total',
    'quotaId': quotaId,
    'offerEndsAt': Timestamp.fromDate(endsAt),
    'suspended': suspended,
  };

  Offer copyWith({
    OfferPlan? plan,
    int? quotaCards,
    bool? monthly,
    String? quotaId,
    DateTime? endsAt,
    bool? suspended,
  }) => Offer(
    plan: plan ?? this.plan,
    quotaCards: quotaCards ?? this.quotaCards,
    monthly: monthly ?? this.monthly,
    quotaId: quotaId ?? this.quotaId,
    endsAt: endsAt ?? this.endsAt,
    suspended: suspended ?? this.suspended,
  );

  static String newQuotaId(DateTime now) {
    final t = now.toUtc().toIso8601String().replaceAll(RegExp('[^0-9]'), '');
    return 'offre-${t.substring(0, 12)}';
  }

  /// Document `usage/{id}` où compter une sortie faite à [now].
  String usageId(DateTime now) {
    final utc = now.toUtc();
    return monthly ? 'mois-${utc.year}-${utc.month}' : quotaId;
  }
}

enum OfferLevel { ok, warning, blocked }

/// Offre et cartes déjà sorties : ce qui est encore permis, et le message.
class OfferStatus {
  static const warningRatio = 0.8;
  static const _contact = 'Contactez votre fournisseur.';

  final Offer? offer;
  final int used;
  final DateTime now;

  const OfferStatus(this.offer, this.used, this.now);

  /// Service fermé : ni nouveau lot, ni carte de visite. Tout ce qui est
  /// commencé se termine, et les données restent lisibles.
  String? get closedReason {
    final o = offer;
    if (o == null) return 'Aucune offre active. $_contact';
    if (o.suspended) return 'Service suspendu. $_contact';
    if (!o.endsAt.isAfter(now)) {
      return 'Offre terminée le ${formatDate(o.endsAt)}. $_contact';
    }
    return null;
  }

  bool get quotaReached => offer != null && used >= offer!.quotaCards;

  /// Motif du refus d'un nouveau lot, ou `null` s'il est permis.
  String? get newBatchRefusal =>
      closedReason ??
      (quotaReached
          ? 'Volume de cartes atteint ($used sur ${offer!.quotaCards}). '
                '$_contact'
          : null);

  OfferLevel get level {
    if (newBatchRefusal != null) return OfferLevel.blocked;
    final o = offer!;
    return used >= o.quotaCards * warningRatio ||
            o.endsAt.difference(now).inDays < 14
        ? OfferLevel.warning
        : OfferLevel.ok;
  }

  String get message {
    final refusal = newBatchRefusal;
    if (refusal != null) {
      return '$refusal Les lots commencés peuvent être terminés.';
    }
    final o = offer!;
    return '$used cartes sorties sur ${o.quotaCards}'
        '${o.monthly ? ' ce mois-ci' : ''} · offre ${o.plan.label} '
        "jusqu'au ${formatDate(o.endsAt)}";
  }

  /// Relire les règles : un lot commencé peut toujours perdre des cartes ;
  /// quota atteint, il garde au plus sa taille.
  String? resubmitRefusal(List<String> before, List<String> after) {
    if (before.toSet().containsAll(after)) return null;
    return closedReason ??
        (after.length <= before.length ? null : newBatchRefusal);
  }

  static String formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/'
      '${d.month.toString().padLeft(2, '0')}/${d.year}';
}
