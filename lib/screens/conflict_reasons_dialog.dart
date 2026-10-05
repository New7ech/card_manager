import 'package:flutter/material.dart';

import '../core/services/card_identifier.dart';

/// Cartes imprimées entre-temps par un autre lot pendant une confirmation
/// en cours : un motif de réimpression est exigé pour chacune avant de
/// reprendre. Retourne clé de carte -> motif, ou `null` si abandon.
Future<Map<String, String>?> askConflictReasons(
  BuildContext context,
  List<String> conflictValues,
) async {
  final controllers = {
    for (final value in conflictValues) value: TextEditingController(),
  };
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('Cartes imprimees entre-temps'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Ces cartes ont ete imprimees par un autre lot pendant la '
              'confirmation. Indiquez le motif de reimpression pour '
              'chacune afin de terminer.',
            ),
            const SizedBox(height: 12),
            for (final entry in controllers.entries)
              TextField(
                controller: entry.value,
                maxLength: 200,
                decoration: InputDecoration(labelText: 'Motif — ${entry.key}'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Plus tard'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Valider'),
        ),
      ],
    ),
  );
  final reasons = <String, String>{};
  for (final entry in controllers.entries) {
    final id = CardIdentifier.tryParse(CardIdType.matricule, entry.key);
    if (id != null) reasons[id.key] = entry.value.text.trim();
    entry.value.dispose();
  }
  return ok == true ? reasons : null;
}
