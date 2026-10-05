import 'package:flutter/material.dart';

import '../core/services/card_identifier.dart';

/// Cartes imprimées entre-temps par un autre lot pendant une confirmation
/// en cours : un motif de réimpression est exigé pour chacune avant de
/// reprendre. [conflictKeys] : clés `cards/{key}`. Retourne clé -> motif, ou
/// `null` si abandon.
Future<Map<String, String>?> askConflictReasons(
  BuildContext context,
  List<String> conflictKeys,
) async {
  final controllers = {
    for (final key in conflictKeys) key: TextEditingController(),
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
                decoration: InputDecoration(
                  labelText: 'Motif — ${CardIdentifier.labelOfKey(entry.key)}',
                ),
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
    reasons[entry.key] = entry.value.text.trim();
    entry.value.dispose();
  }
  return ok == true ? reasons : null;
}
