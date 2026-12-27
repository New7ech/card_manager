import 'dart:async';

import 'package:flutter/material.dart';

import '../core/services/offer.dart';
import '../core/services/org_paths.dart';

/// Offre et volume de cartes de l'organisation. Au menu, n'apparaît que s'il
/// y a quelque chose à faire ; [always] : visible en permanence (admin).
class OfferBanner extends StatefulWidget {
  final bool always;

  const OfferBanner({super.key, this.always = false});

  @override
  State<OfferBanner> createState() => _OfferBannerState();
}

class _OfferBannerState extends State<OfferBanner> {
  StreamSubscription? _organisation;
  StreamSubscription? _usage;
  Offer? _offer;
  String? _usageId;
  int _used = 0;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    // Ce message ne doit jamais empêcher d'ouvrir le menu : sans session ou
    // sans lecture, il reste absent. Les règles contrôlent la validation.
    final OrgPaths org;
    try {
      org = OrgPaths.current;
    } catch (_) {
      return;
    }
    _organisation = org.organisation.snapshots().listen((snapshot) {
      if (!mounted || (!snapshot.exists && snapshot.metadata.isFromCache)) {
        return;
      }
      final offer = Offer.fromOrganisation(snapshot.data());
      setState(() {
        _offer = offer;
        _loaded = offer == null;
      });
      _watch(org, offer?.usageId(DateTime.now()));
    }, onError: (_) {});
  }

  void _watch(OrgPaths org, String? usageId) {
    if (usageId == _usageId) {
      if (usageId != null) setState(() => _loaded = true);
      return;
    }
    _usage?.cancel();
    _usageId = usageId;
    if (usageId == null) return;
    _usage = org.usage.doc(usageId).snapshots().listen((snapshot) {
      if (!mounted) return;
      setState(() {
        _used = (snapshot.data()?['exported'] as num? ?? 0).toInt();
        _loaded = true;
      });
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _organisation?.cancel();
    _usage?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    return OfferNotice(
      status: OfferStatus(_offer, _used, DateTime.now()),
      always: widget.always,
    );
  }
}

/// Affichage seul, sans Firestore.
class OfferNotice extends StatelessWidget {
  final OfferStatus status;
  final bool always;

  const OfferNotice({super.key, required this.status, this.always = false});

  @override
  Widget build(BuildContext context) {
    final level = status.level;
    if (level == OfferLevel.ok && !always) return const SizedBox.shrink();
    final (color, icon) = switch (level) {
      OfferLevel.ok => (Colors.blueGrey, Icons.credit_card),
      OfferLevel.warning => (Colors.orange, Icons.warning_amber_rounded),
      OfferLevel.blocked => (Colors.red, Icons.block),
    };
    final offer = status.offer;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.shade200),
      ),
      child: Row(
        children: [
          Icon(icon, color: color.shade900),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Encre foncée : l'orange sur fond clair manque de contraste.
                Text(
                  status.message,
                  style: const TextStyle(color: Colors.black87),
                ),
                if (offer != null && status.closedReason == null) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: (status.used / offer.quotaCards).clamp(0, 1),
                    color: color.shade700,
                    backgroundColor: color.shade100,
                    semanticsLabel: 'Volume de cartes utilisé',
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
