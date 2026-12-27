import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/admin_actions.dart';
import '../core/services/card_identifier.dart';
import '../core/services/org_paths.dart';
import '../core/services/role_policy.dart';
import 'reason_dialog.dart';

/// Onglet « Historique » du panneau admin : impressions par carte
/// (identifiant) ou par opérateur, lues dans le journal `print_events`
/// et l'historique `cards/{key}`, qu'un admin peut effacer à la demande de
/// la personne.
class AdminHistoryTab extends StatefulWidget {
  const AdminHistoryTab({super.key});

  @override
  State<AdminHistoryTab> createState() => _AdminHistoryTabState();
}

class _AdminHistoryTabState extends State<AdminHistoryTab> {
  final _identifierController = TextEditingController();
  Future<_HistoryResult>? _result;
  String? _selectedOperatorUid;

  final OrgPaths _org = OrgPaths.current;

  late final _members = _org.members.limit(ReadLimits.members).snapshots();

  JsonCollection get _events => _org.printEvents;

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
        final card = await _org.cards
            .doc(id.key)
            .get(const GetOptions(source: Source.server));
        final events = await _events
            .where('cardKey', isEqualTo: id.key)
            .orderBy('createdAt', descending: true)
            .limit(50)
            .get(const GetOptions(source: Source.server));
        return _HistoryResult(
          title: id.toString(),
          cardKey: id.key,
          card: card.data(),
          events: events.docs.map((d) => d.data()).toList(),
        );
      }();
    });
  }

  /// Demande d'effacement d'un étudiant.
  Future<void> _erase(String cardKey) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Effacer cet historique ?'),
        content: const Text(
          'Definitif. La carte sera consideree comme jamais imprimee : une '
          'nouvelle impression ne sera plus signalee comme reimpression.\n\n'
          "Les journaux deja ecrits restent jusqu'a leur date de fin.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Continuer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final reason = await askReason(
      context,
      title: "Motif de l'effacement",
      hint: 'Sans nom ni numero. Ex : demande ecrite du 12/01',
      confirmLabel: 'Effacer',
    );
    if (reason == null || !mounted) return;
    final length = reason.trim().length;
    String message;
    if (length < 3 || length > 200) {
      message = 'Motif obligatoire (3 a 200 caracteres).';
    } else {
      try {
        await AdminActions.eraseCard(cardKey, reason);
        message = 'Historique efface.';
        if (mounted) setState(() => _result = null);
      } on AdminActionException catch (e) {
        message = e.message;
      } on AccessDeniedException catch (e) {
        message = e.message;
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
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
          stream: _members,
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
        if (card != null) ...[
          Text('Effacement prevu apres le ${_formatDate(card['expireAt'])}.'),
          TextButton.icon(
            icon: const Icon(Icons.delete_outline),
            label: const Text('Effacer cet historique'),
            onPressed: () => _erase(result.cardKey!),
          ),
        ],
        const SizedBox(height: 8),
        if (result.events.isEmpty) const Text('Aucun evenement conserve.'),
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
  final String? cardKey;
  final Map<String, dynamic>? card;
  final List<Map<String, dynamic>> events;

  const _HistoryResult({
    required this.title,
    this.cardKey,
    this.card,
    required this.events,
  });
}
