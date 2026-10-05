import 'package:flutter/material.dart';

import '../core/services/card_identifier.dart';

/// Cartes imprimées entre-temps par un autre lot pendant une confirmation
/// en cours : un motif de réimpression est exigé pour chacune avant de
/// reprendre. [conflictKeys] : clés `cards/{key}`. Retourne clé -> motif, ou
/// `null` si abandon.
Future<Map<String, String>?> askConflictReasons(
  BuildContext context,
  List<String> conflictKeys,
) {
  return showDialog<Map<String, String>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ConflictReasonsDialog(conflictKeys: conflictKeys),
  );
}

class _ConflictReasonsDialog extends StatefulWidget {
  final List<String> conflictKeys;

  const _ConflictReasonsDialog({required this.conflictKeys});

  @override
  State<_ConflictReasonsDialog> createState() => _ConflictReasonsDialogState();
}

class _ConflictReasonsDialogState extends State<_ConflictReasonsDialog> {
  // Libérés seulement quand la fenêtre a quitté l'écran (voir reason_dialog).
  late final Map<String, TextEditingController> _controllers = {
    for (final key in widget.conflictKeys) key: TextEditingController(),
  };

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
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
            for (final entry in _controllers.entries)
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
          onPressed: () => Navigator.pop(context),
          child: const Text('Plus tard'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, {
            for (final entry in _controllers.entries)
              entry.key: entry.value.text.trim(),
          }),
          child: const Text('Valider'),
        ),
      ],
    );
  }
}
