import 'package:flutter/material.dart';

/// Rapport du scanner PDF à partager. Sans nom par défaut : le partage sort
/// de l'application, vers n'importe quel destinataire.
String ocrReportText(Map<String, dynamic> result, {bool withNames = false}) {
  final total = (result['total_cards'] as num?)?.toInt() ?? 0;
  final students = (result['students'] as List?) ?? const [];
  return [
    "RAPPORT D'EXTRACTION OCR",
    'Cartes detectees : $total',
    'Cartes reconnues : ${students.length}',
    'Cartes non reconnues : ${total - students.length}',
    '',
    for (final (i, s) in students.indexed)
      '${i + 1}. Page ${s['page'] ?? '?'}, position ${s['index'] ?? '?'}'
          '${withNames ? ' : ${s['nom'] ?? ''} ${s['prenom'] ?? ''}' : ''}',
  ].join('\n');
}

/// `false` : sans noms ; `true` : avec les noms ; `null` : annulé.
Future<bool?> askOcrReportNames(BuildContext context) => showDialog<bool>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: const Text('Partager le rapport'),
    content: const Text(
      'Par defaut, le rapport ne contient aucun nom. Avec les noms, il '
      'devient un fichier de donnees personnelles : ne l\'envoyez qu\'a une '
      'personne autorisee.',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(ctx, true),
        child: const Text('Avec les noms'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(ctx, false),
        child: const Text('Sans les noms'),
      ),
    ],
  ),
);
