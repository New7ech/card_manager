import 'package:flutter/material.dart';

import '../core/services/offer.dart';

/// Réglage de l'offre d'une organisation par le super-admin. Rend l'offre à
/// enregistrer, ou `null`.
class OfferDialog extends StatefulWidget {
  final String name;
  final Offer? offer;

  /// Cartes déjà sorties ; `null` si la lecture a échoué.
  final int? used;

  const OfferDialog({
    super.key,
    required this.name,
    required this.offer,
    required this.used,
  });

  @override
  State<OfferDialog> createState() => _OfferDialogState();
}

class _OfferDialogState extends State<OfferDialog> {
  final _formKey = GlobalKey<FormState>();
  late Offer _offer =
      widget.offer ?? Offer.start(OfferPlan.decouverte, DateTime.now());
  late final _quota = TextEditingController(text: '${_offer.quotaCards}');
  bool _restart = false;

  @override
  void dispose() {
    _quota.dispose();
    super.dispose();
  }

  void _choosePlan(OfferPlan? plan) {
    if (plan == null) return;
    setState(() {
      _offer = _offer.copyWith(plan: plan, monthly: plan.monthly);
      _quota.text = '${plan.defaultCards}';
      // Une autre formule commence avec son propre compteur.
      _restart = plan != widget.offer?.plan;
    });
  }

  Future<void> _chooseEnd() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _offer.endsAt.isBefore(now) ? now : _offer.endsAt,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 5),
    );
    if (date == null || !mounted) return;
    setState(
      () => _offer = _offer.copyWith(
        endsAt: DateTime(date.year, date.month, date.day, 23, 59),
      ),
    );
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(
      context,
      _offer.copyWith(
        quotaCards: int.parse(_quota.text.trim()),
        quotaId: _restart ? Offer.newQuotaId(DateTime.now()) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final used = widget.used;
    return AlertDialog(
      title: Text(widget.name),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.offer == null
                    ? 'Aucune offre enregistrée.'
                    : used == null
                    ? 'Volume utilisé : lecture impossible.'
                    : '$used carte(s) sortie(s) sur la période en cours.',
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<OfferPlan>(
                initialValue: _offer.plan,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Offre'),
                items: [
                  for (final plan in OfferPlan.values)
                    DropdownMenuItem(value: plan, child: Text(plan.label)),
                ],
                onChanged: _choosePlan,
              ),
              TextFormField(
                controller: _quota,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: _offer.monthly
                      ? 'Cartes incluses par mois'
                      : "Cartes incluses sur la durée de l'offre",
                ),
                validator: (v) {
                  final n = int.tryParse(v!.trim());
                  return n != null && n >= 1 && n <= 1000000
                      ? null
                      : 'Un nombre de 1 à 1 000 000';
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text("Fin de l'offre"),
                subtitle: Text(OfferStatus.formatDate(_offer.endsAt)),
                trailing: const Icon(Icons.calendar_today),
                onTap: _chooseEnd,
              ),
              if (!_offer.monthly)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Remettre le compteur à zéro'),
                  subtitle: const Text(
                    'Renouvellement. Pour un pack de plus, augmentez '
                    'seulement le nombre de cartes.',
                  ),
                  value: _restart,
                  onChanged: (v) => setState(() => _restart = v!),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Suspendre'),
                subtitle: const Text(
                  'Aucun nouveau lot. Les lots commencés, la consultation et '
                  "l'export des données restent ouverts.",
                ),
                value: _offer.suspended,
                onChanged: (v) =>
                    setState(() => _offer = _offer.copyWith(suspended: v)),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(onPressed: _save, child: const Text('Enregistrer')),
      ],
    );
  }
}
