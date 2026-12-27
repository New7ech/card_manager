// Texte des rapports d'impression (audit et final), construit à partir du
// lot et du journal `print_events` (qui fait foi). Données minimisées : ni
// nom d'étudiant, ni photo, ni PDF ; seules les cartes RÉIMPRIMÉES sont
// listées (identifiant + motif).

import 'batch_state.dart';
import 'card_identifier.dart';

// Matricule, ou « empreinte XXXXXXXX » pour un identifiant automatique.
String _cardLabel(Map<String, dynamic> event) {
  final key = event['cardKey'];
  return key is String ? CardIdentifier.labelOfKey(key) : '${event['value']}';
}

String _formatDate(DateTime? date) {
  if (date == null) return 'inconnue';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(date.day)}/${two(date.month)}/${date.year} '
      '${two(date.hour)}:${two(date.minute)}';
}

/// [createdAt] / [confirmedAt] : dates déjà converties (Timestamp -> DateTime).
String buildBatchReport({
  required String batchId,
  required String kind,
  required Map<String, dynamic> batch,
  required List<Map<String, dynamic>> events,
  DateTime? createdAt,
  DateTime? confirmedAt,
}) {
  final status = BatchStatus.tryParse(batch['status'] as String?);
  final reprints = events.where((e) => e['kind'] == 'reprint').toList()
    ..sort((a, b) => '${a['value']}'.compareTo('${b['value']}'));
  final removed = (batch['removedCount'] as num?)?.toInt() ?? 0;
  final cancelReason = (batch['cancelReason'] as String? ?? '').trim();

  final lines = <String>[
    kind == 'audit'
        ? '[Audit] Impression confirmee - Lot $batchId'
        : '[Rapport final] Lot $batchId',
    'Operateur : ${batch['ownerName'] ?? 'inconnu'}',
    'Cree le : ${_formatDate(createdAt)}',
    'Confirme le : ${_formatDate(confirmedAt)}',
    'Statut : ${status?.label ?? batch['status']}',
    'Cartes imprimees : ${events.length} (dont ${reprints.length} reimpression(s))',
    'Cartes retirees du lot : $removed',
    if ((batch['exportCount'] as num? ?? 0) > 0)
      'Sorties du PDF : ${batch['exportCount']}',
    if (batch['lateReasons'] == true)
      'Motif de reimpression ajoute apres la sortie du PDF',
    for (final item in batch['items'] as List? ?? const [])
      if (item is Map &&
          item['readValue'] != null &&
          item['decision'] != 'removed')
        'Numero saisi different du numero lu : ${item['value']} '
            '(lu : ${item['readValue']})',
    if (cancelReason.isNotEmpty) "Motif d'annulation : $cancelReason",
  ];
  if (reprints.isNotEmpty) {
    lines.add('Reimpressions :');
    for (final e in reprints) {
      lines.add(
        '- ${_cardLabel(e)} (impression n.${e['printIndex']}) - motif : ${e['reason']}',
      );
    }
  }
  return lines.join('\n');
}
