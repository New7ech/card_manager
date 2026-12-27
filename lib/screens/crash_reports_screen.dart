import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/org_paths.dart';

/// Dernières erreurs imprévues de l'app, pour le super-admin. Aucune donnée
/// de client : type d'erreur, version et lignes de code seulement.
class CrashReportsScreen extends StatefulWidget {
  const CrashReportsScreen({super.key});

  @override
  State<CrashReportsScreen> createState() => _CrashReportsScreenState();
}

class _CrashReportsScreenState extends State<CrashReportsScreen> {
  final _reports = RootPaths.crashReports
      .orderBy('createdAt', descending: true)
      .limit(ReadLimits.page)
      .get();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Plantages')),
    body: FutureBuilder<QuerySnapshot<Map<String, dynamic>>>(
      future: _reports,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Impossible de charger la liste.'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return CrashReportList(
          reports: [for (final d in snapshot.data!.docs) d.data()],
        );
      },
    ),
  );
}

class CrashReportList extends StatelessWidget {
  final List<Map<String, dynamic>> reports;

  const CrashReportList({super.key, required this.reports});

  @override
  Widget build(BuildContext context) {
    if (reports.isEmpty) {
      return const Center(child: Text('Aucun plantage signalé.'));
    }
    return ListView(
      children: [
        for (final r in reports)
          ExpansionTile(
            title: Text(
              '${r['type']}${'${r['code']}'.isEmpty ? '' : ' (${r['code']})'}',
            ),
            subtitle: Text(
              '${_date(r['createdAt'])} · ${r['version']} · ${r['platform']}',
            ),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                '${r['stack']}'.isEmpty
                    ? 'Aucune ligne de code connue.'
                    : '${r['stack']}',
              ),
            ],
          ),
      ],
    );
  }

  static String _date(Object? value) {
    if (value is! Timestamp) return 'Date inconnue';
    final d = value.toDate();
    String two(int n) => '$n'.padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }
}
