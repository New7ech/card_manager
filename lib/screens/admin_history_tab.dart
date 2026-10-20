import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/card_identifier.dart';

/// Onglet « Historique » du panneau admin : impressions par carte
/// (identifiant) ou par opérateur, lues dans le journal `print_events`
/// (4 derniers mois) et la trace minimale `cards/{key}`.
class AdminHistoryTab extends StatefulWidget {
  const AdminHistoryTab({super.key});

  @override
  State<AdminHistoryTab> createState() => _AdminHistoryTabState();
}

class _AdminHistoryTabState extends State<AdminHistoryTab> {
  final _identifierController = TextEditingController();
  Future<_HistoryResult>? _result;
  String? _selectedOperatorUid;

  CollectionReference<Map<String, dynamic>> get _events =>
      FirebaseFirestore.instance.collection('print_events');

  @override
  void dispose() {
    _identifierController.dispose();
    super.dispose();
  }

  void _searchByCard() {
    String? error;
    // « UJKZ-2026-2027-N04811420262 » : identifiant lu sur la carte (INE).
    final isIne = RegExp(
      r'^[A-Z]+-.+-N\d{11}$',
    ).hasMatch(CardIdentifier.normalize(_identifierController.text));
    final id = CardIdentifier.tryParse(
      isIne ? CardIdType.ine : CardIdType.matricule,
      _identifierController.text,
      onError: (m) => error = m,
    );
    if (id == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(error ?? 'Identifiant invalide.')),
        );
      return;
    }
    setState(() {
      _result = () async {
        final card = await FirebaseFirestore.instance
            .collection('cards')
            .doc(id.key)
            .get(const GetOptions(source: Source.server));
        final events = await _events
            .where('cardKey', isEqualTo: id.key)
            .orderBy('createdAt', descending: true)
            .limit(50)
            .get(const GetOptions(source: Source.server));
        return _HistoryResult(
          title: id.toString(),
          card: card.data(),
          events: events.docs.map((d) => d.data()).toList(),
        );
      }();
    });
  }

  void _searchByOperator(String uid, String username) {
    setState(() {
      _selectedOperatorUid = uid;
      _result = () async {
        final events = await _events
            .where('operatorUid', isEqualTo: uid)
            .orderBy('createdAt', descending: true)
            .limit(50)
            .get(const GetOptions(source: Source.server));
        return _HistoryResult(
          title: 'Operateur $username',
          events: events.docs.map((d) => d.data()).toList(),
        );
      }();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Par carte',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _identifierController,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Matricule'),
                onSubmitted: (_) => _searchByCard(),
              ),
            ),
            IconButton(
              tooltip: 'Rechercher',
              icon: const Icon(Icons.search),
              onPressed: _searchByCard,
            ),
          ],
        ),
        const SizedBox(height: 16),
        const Text(
          'Par operateur',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance.collection('users').snapshots(),
          builder: (context, snapshot) {
            final users = snapshot.data?.docs ?? [];
            return DropdownButton<String>(
              isExpanded: true,
              hint: const Text('Choisir un operateur'),
              value: _selectedOperatorUid,
              items: [
                for (final doc in users)
                  DropdownMenuItem(
                    value: doc.id,
                    child: Text(doc.data()['username']?.toString() ?? doc.id),
                  ),
              ],
              onChanged: (uid) {
                if (uid == null) return;
                final doc = users.firstWhere((d) => d.id == uid);
                _searchByOperator(
                  uid,
                  doc.data()['username']?.toString() ?? uid,
                );
              },
            );
          },
        ),
        const SizedBox(height: 16),
        if (_result != null)
          FutureBuilder<_HistoryResult>(
            future: _result,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text(
                  'Historique inaccessible (connexion requise).',
                );
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              return _buildResult(snapshot.data!);
            },
          ),
      ],
    );
  }

  Widget _buildResult(_HistoryResult result) {
    final card = result.card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          result.title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        if (card != null)
          Text(
            'Imprimee ${card['printCount'] ?? 0} fois · derniere impression : '
            '${_formatDate(card['lastPrintedAt'])}',
          )
        else if (result.events.isEmpty && result.title.startsWith('Matricule'))
          const Text('Jamais imprimee.'),
        const SizedBox(height: 8),
        if (result.events.isEmpty)
          const Text('Aucun evenement sur les 4 derniers mois.'),
        for (final event in result.events)
          Card(
            child: ListTile(
              dense: true,
              leading: Icon(
                event['kind'] == 'reprint' ? Icons.replay : Icons.print,
                color: event['kind'] == 'reprint' ? Colors.red.shade700 : null,
              ),
              title: Text(
                '${CardIdentifier.labelOfKey('${event['cardKey']}')} · '
                '${event['kind'] == 'reprint' ? 'Reimpression' : 'Impression'}'
                ' n.${event['printIndex'] ?? '?'}',
              ),
              subtitle: Text(
                '${_formatDate(event['createdAt'])} · '
                '${event['operatorName'] ?? ''} · lot ${event['batchId'] ?? ''}'
                '${(event['reason'] ?? '').toString().isEmpty ? '' : '\nMotif : ${event['reason']}'}',
              ),
            ),
          ),
      ],
    );
  }

  String _formatDate(dynamic value) {
    if (value is! Timestamp) return 'inconnue';
    final d = value.toDate();
    return '${d.day.toString().padLeft(2, '0')}/'
        '${d.month.toString().padLeft(2, '0')}/${d.year} '
        '${d.hour.toString().padLeft(2, '0')}:'
        '${d.minute.toString().padLeft(2, '0')}';
  }
}

class _HistoryResult {
  final String title;
  final Map<String, dynamic>? card;
  final List<Map<String, dynamic>> events;

  const _HistoryResult({required this.title, this.card, required this.events});
}
