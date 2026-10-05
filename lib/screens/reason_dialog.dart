import 'package:flutter/material.dart';

/// Fenêtre de saisie d'un motif. Le champ de texte appartient au widget et
/// n'est libéré qu'une fois la fenêtre retirée de l'écran (après son
/// animation de fermeture) : le libérer juste après `showDialog` provoquait
/// l'erreur « TextEditingController used after being disposed » (écran rouge).
/// Retourne le texte saisi, ou `null` si l'utilisateur annule.
Future<String?> askReason(
  BuildContext context, {
  required String title,
  required String hint,
  String cancelLabel = 'Annuler',
  String confirmLabel = 'Valider',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _ReasonDialog(
      title: title,
      hint: hint,
      cancelLabel: cancelLabel,
      confirmLabel: confirmLabel,
    ),
  );
}

class _ReasonDialog extends StatefulWidget {
  final String title;
  final String hint;
  final String cancelLabel;
  final String confirmLabel;

  const _ReasonDialog({
    required this.title,
    required this.hint,
    required this.cancelLabel,
    required this.confirmLabel,
  });

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 200,
        decoration: InputDecoration(hintText: widget.hint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.cancelLabel),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
