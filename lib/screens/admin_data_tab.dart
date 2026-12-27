import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/services/admin_actions.dart';
import '../core/services/org_paths.dart';
import '../core/services/organisation_export.dart';
import '../core/services/retention.dart';
import '../core/services/role_policy.dart';

/// Onglet « Données » du panneau admin : durées de conservation et export
/// complet. L'effacement d'une personne se fait depuis « Historique ».
class AdminDataTab extends StatefulWidget {
  const AdminDataTab({super.key});

  @override
  State<AdminDataTab> createState() => _AdminDataTabState();
}

class _AdminDataTabState extends State<AdminDataTab> {
  late final _organisation = OrgPaths.current.organisation.snapshots();
  RetentionPeriods? _edited;
  String? _progress;

  bool get _isBusy => _progress != null;

  Future<void> _run(String progress, Future<String?> Function() action) async {
    setState(() => _progress = progress);
    String? message;
    try {
      message = await action();
    } on AdminActionException catch (e) {
      message = e.message;
    } on AccessDeniedException catch (e) {
      message = e.message;
    } catch (_) {
      message = 'Operation impossible. Verifiez la connexion internet.';
    }
    if (!mounted) return;
    setState(() => _progress = null);
    if (message == null) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _confirm(String title, String text, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _save(RetentionPeriods periods) async {
    final ok = await _confirm(
      'Changer les durees ?',
      'Journaux : ${RetentionPeriods.label(periods.journalDays)}. '
          'Historique des cartes : ${RetentionPeriods.label(periods.cardDays)}.'
          '\n\nSeuls les nouveaux enregistrements sont concernes : ceux qui '
          'existent gardent leur date de fin.',
      'Enregistrer',
    );
    if (!ok || !mounted) return;
    await _run('Enregistrement...', () async {
      await AdminActions.setRetention(periods);
      _edited = null;
      return 'Durees enregistrees.';
    });
  }

  Future<void> _export() async {
    final ok = await _confirm(
      'Exporter toutes les donnees ?',
      "Le fichier contiendra des donnees personnelles (numeros d'etudiant, "
          "noms et emails des membres). Gardez-le en lieu sur. L'export est "
          'note dans le journal.',
      'Exporter',
    );
    if (!ok || !mounted) return;
    await _run('Preparation...', () async {
      final bytes = await OrganisationExport.run(
        onProgress: (name, count) {
          if (mounted) setState(() => _progress = '$name : $count');
        },
      );
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final name = 'export_${OrgPaths.current.orgId}_$date.json';
      if (kIsWeb) {
        await XFile.fromData(
          bytes,
          name: name,
          mimeType: 'application/json',
        ).saveTo(name);
        return 'Export telecharge : $name';
      }
      final target = await FilePicker.platform.saveFile(
        dialogTitle: "Enregistrer l'export",
        fileName: name,
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: bytes,
      );
      if (target == null) return 'Export non enregistre.';
      // Sur ordinateur, la fenêtre ne fait que choisir l'emplacement.
      if (!Platform.isAndroid && !Platform.isIOS) {
        await File(target).writeAsBytes(bytes);
      }
      return 'Export enregistre : $target';
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_isBusy) ...[
          const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_progress!),
          ),
        ],
        _title('Durees de conservation'),
        StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: _organisation,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text("Impossible de lire l'organisation.");
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            return RetentionForm(
              saved: RetentionPeriods.fromOrganisation(snapshot.data!.data()),
              edited: _edited,
              enabled: !_isBusy,
              onChanged: (periods) => setState(() => _edited = periods),
              onSave: _save,
            );
          },
        ),
        const SizedBox(height: 24),
        _title("Export de l'organisation"),
        const Text(
          'Un fichier JSON avec les membres, les lots, les impressions, les '
          "sorties, les rapports et le journal. Aucune photo : l'application "
          "n'en envoie jamais sur le serveur.",
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            icon: const Icon(Icons.download),
            label: const Text('Exporter les donnees'),
            onPressed: _isBusy ? null : _export,
          ),
        ),
        const SizedBox(height: 24),
        _title("Demande d'une personne"),
        const Text(
          "Pour effacer l'historique d'un etudiant : onglet « Historique », "
          'recherchez son numero, puis « Effacer cet historique ». Pour un '
          'membre : il supprime son compte dans « Mon compte », ou vous le '
          'supprimez dans « Utilisateurs ».',
        ),
      ],
    );
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
    ),
  );
}

/// Choix des deux durées, séparé de Firestore pour les tests.
class RetentionForm extends StatelessWidget {
  final RetentionPeriods saved;
  final RetentionPeriods? edited;
  final bool enabled;
  final ValueChanged<RetentionPeriods> onChanged;
  final ValueChanged<RetentionPeriods> onSave;

  const RetentionForm({
    super.key,
    required this.saved,
    required this.edited,
    required this.enabled,
    required this.onChanged,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final periods = edited ?? saved;
    final changed =
        periods.journalDays != saved.journalDays ||
        periods.cardDays != saved.cardDays;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _choice(
          'Journaux (lots, impressions, sorties, rapports)',
          periods.journalDays,
          RetentionPeriods.journalChoices,
          (days) =>
              RetentionPeriods(journalDays: days, cardDays: periods.cardDays),
        ),
        const SizedBox(height: 12),
        _choice(
          'Historique des cartes (contre la reimpression)',
          periods.cardDays,
          RetentionPeriods.cardChoices,
          (days) => RetentionPeriods(
            journalDays: periods.journalDays,
            cardDays: days,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          periods.isValid
              ? "Une carte dont l'historique est efface est de nouveau "
                    'consideree comme jamais imprimee. Durees a faire valider '
                    'par votre juriste.'
              : "L'historique des cartes doit durer au moins autant que les "
                    'journaux.',
          style: periods.isValid ? null : TextStyle(color: Colors.red.shade800),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: enabled && changed && periods.isValid
              ? () => onSave(periods)
              : null,
          child: const Text('Enregistrer les durees'),
        ),
      ],
    );
  }

  Widget _choice(
    String label,
    int value,
    List<int> choices,
    RetentionPeriods Function(int days) build,
  ) => DropdownButtonFormField<int>(
    key: ValueKey('$label$value'),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final days in choices)
        DropdownMenuItem(
          value: days,
          child: Text(RetentionPeriods.label(days)),
        ),
    ],
    onChanged: enabled ? (days) => onChanged(build(days ?? value)) : null,
  );
}
