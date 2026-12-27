import 'package:flutter/material.dart';

typedef DuplicationRequest = ({int copies, String reason});

/// « Classer carte de visite » : nombre de copies et motif (tracés).
Future<DuplicationRequest?> askDuplication(BuildContext context) =>
    showDialog<DuplicationRequest>(
      context: context,
      builder: (_) => const _DuplicationDialog(),
    );

class _DuplicationDialog extends StatefulWidget {
  const _DuplicationDialog();

  @override
  State<_DuplicationDialog> createState() => _DuplicationDialogState();
}

class _DuplicationDialogState extends State<_DuplicationDialog> {
  final _reason = TextEditingController();
  int _copies = 10;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _reason.text.trim().length >= 3;
    return AlertDialog(
      title: const Text('Nombre de copies'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$_copies copies',
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
            ),
            Slider(
              value: _copies.toDouble(),
              min: 1,
              max: 30,
              divisions: 29,
              label: '$_copies',
              onChanged: (v) => setState(() => _copies = v.round()),
            ),
            TextField(
              controller: _reason,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'Motif ou client (obligatoire)',
                hintText: 'Ex : commande de la boutique',
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        ElevatedButton(
          onPressed: ready
              ? () => Navigator.pop(context, (
                  copies: _copies,
                  reason: _reason.text.trim(),
                ))
              : null,
          child: const Text('Valider'),
        ),
      ],
    );
  }
}
