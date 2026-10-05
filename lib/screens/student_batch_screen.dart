import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'conflict_reasons_dialog.dart';

import '../core/services/auth_service.dart';
import '../core/services/batch_service.dart';
import '../core/services/batch_state.dart';
import '../core/services/card_identifier.dart';
import '../core/services/database_service.dart';
import '../core/services/file_service.dart';
import '../core/services/hash_service.dart';
import '../core/services/pdf_service.dart';
import '../core/services/print_history_service.dart';
import '../core/services/role_policy.dart';
import '../core/services/student_batch.dart';
import '../core/services/student_draft_store.dart';

/// « Classer carte d'étudiant » : identification de chaque carte, lecture de
/// l'historique central sur le serveur, décisions de réimpression, puis cycle
/// de vie du lot (contrôlé -> PDF préparé -> enregistré / envoyé ->
/// impression confirmée), chaque étape étant validée par le serveur.
class StudentBatchScreen extends StatefulWidget {
  /// Nouvelles images importées (nouveau lot).
  final List<File> files;

  /// Brouillon sauvegardé à reprendre (à la place de [files]).
  final SavedStudentDraft? saved;

  /// Injectable pour les tests ; par défaut, lecture Firestore côté serveur.
  final PrintHistoryService? historyService;

  /// Injectable pour les tests ; par défaut, transactions Firestore.
  final BatchService? batchService;

  /// Injectable pour les tests ; par défaut, dossier de l'application.
  final StudentDraftStore? draftStore;

  const StudentBatchScreen({
    super.key,
    this.files = const [],
    this.saved,
    this.historyService,
    this.batchService,
    this.draftStore,
  });

  @override
  State<StudentBatchScreen> createState() => _StudentBatchScreenState();
}

class _StudentBatchScreenState extends State<StudentBatchScreen> {
  StudentBatchDraft? _draft;
  bool _isBusy = true;
  String _busyMessage = 'Analyse des doublons exacts...';

  // État du lot tel que confirmé par le serveur (brouillon = local).
  String? _batchId;
  BatchStatus _status = BatchStatus.brouillon;

  // Identifiant proposé au serveur dès la première validation : si la
  // réponse se perd, la resynchronisation retrouve le lot créé.
  String _requestedBatchId = newBatchId();
  File? _pdfFile;

  PrintHistoryService get _history =>
      widget.historyService ?? PrintHistoryService.instance;

  BatchService get _batches => widget.batchService ?? BatchService.instance;

  StudentDraftStore get _store =>
      widget.draftStore ?? StudentDraftStore.instance;

  bool get _isEditable => _status == BatchStatus.brouillon;

  @override
  void initState() {
    super.initState();
    _prepareDraft();
  }

  Future<void> _prepareDraft() async {
    final saved = widget.saved;
    if (saved != null) {
      await _resumeDraft(saved);
      return;
    }
    StudentBatchDraft draft;
    try {
      final result = await HashService.processDuplicates(widget.files);
      draft = StudentBatchDraft(
        sourcePaths: result.uniqueFiles.map((f) => f.path).toList(),
        exactDuplicatesRemoved: result.duplicates.length,
      );
    } catch (_) {
      draft = StudentBatchDraft(
        sourcePaths: widget.files.map((f) => f.path).toList(),
      );
    }
    _setBusy(true, 'Calcul des identifiants automatiques...');
    await _computeFingerprints(draft);
    if (!mounted) return;
    setState(() {
      _draft = draft;
      _isBusy = false;
    });
    _persist();
  }

  /// Identifiant automatique de chaque carte : empreinte SHA-256 du fichier
  /// (aucune saisie). Un fichier illisible reste sans identifiant : un
  /// matricule devra alors être saisi.
  Future<void> _computeFingerprints(StudentBatchDraft draft) async {
    for (var i = 0; i < draft.cards.length; i++) {
      try {
        final hash = await HashService.calculateSha256(
          File(draft.cards[i].sourcePath),
        );
        draft.setFingerprint(i, hash);
      } catch (_) {
        // Fichier illisible : saisie du matricule obligatoire.
      }
    }
  }

  // ── Hors ligne : brouillon local et resynchronisation ───────────────────

  /// Reprend un brouillon sauvegardé : identifiants restaurés, historique à
  /// revérifier en ligne, état du lot relu sur le serveur s'il existe.
  Future<void> _resumeDraft(SavedStudentDraft saved) async {
    final draft = saved.toDraft();
    await _computeFingerprints(draft);
    if (!mounted) return;
    setState(() {
      _draft = draft;
      _batchId = saved.batchId;
      _requestedBatchId = saved.pendingBatchId;
      _status = saved.status;
      final pdf = saved.pdfPath;
      _pdfFile = pdf != null && File(pdf).existsSync() ? File(pdf) : null;
      _isBusy = false;
    });
    if (saved.missingFiles > 0) {
      _showSnackBar(
        '${saved.missingFiles} image(s) introuvable(s) ont ete retiree(s) '
        'du brouillon.',
        isError: true,
      );
    }
    await _resyncWithServer();
  }

  /// Sauvegarde locale du brouillon (aucune donnée envoyée). Effacée quand
  /// le lot est terminé.
  void _persist() {
    final draft = _draft;
    if (draft == null) return;
    final Future<void> operation = _status.isTerminal
        ? _store.clear()
        : _store.save(
            draft,
            batchId: _batchId,
            pendingBatchId: _requestedBatchId,
            status: _status,
            pdfPath: _pdfFile?.path,
          );
    operation.catchError((_) {});
  }

  /// Après un échec (coupure réseau, refus), relit l'état du lot sur le
  /// serveur : si la réponse a été perdue alors que le serveur avait appliqué
  /// la transition, l'écran s'aligne sur l'état serveur réel.
  Future<void> _resyncWithServer() async {
    final batchId = _batchId ?? _requestedBatchId;
    final serverStatus = await _batches.fetchServerStatus(batchId);
    if (!mounted || serverStatus == null) return;
    if (serverStatus == _status && _batchId != null) return;
    setState(() {
      _batchId = batchId;
      _status = serverStatus;
    });
    _persist();
    _showSnackBar('Etat du lot selon le serveur : ${serverStatus.label}.');
  }

  void _setBusy(bool value, [String message = '']) {
    if (!mounted) return;
    setState(() {
      _isBusy = value;
      _busyMessage = message;
    });
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    // Le dernier message remplace le précédent (pas de file d'attente).
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Colors.red.shade800 : null,
        ),
      );
  }

  bool _ensureAllowed() {
    try {
      AuthService.instance.requirePermission(AppAction.classerCarteEtudiant);
      return true;
    } on AccessDeniedException catch (e) {
      _showSnackBar(e.message, isError: true);
      return false;
    }
  }

  // ── Historique ──────────────────────────────────────────────────────────

  Future<void> _checkHistory() async {
    final draft = _draft!;
    if (!_ensureAllowed()) return;
    _setBusy(true, "Verification de l'historique sur le serveur...");
    try {
      final results = await _history.fetch(draft.keysToCheck);
      if (!mounted) return;
      setState(() => draft.applyHistory(results, DateTime.now()));
      final printed = draft.cards
          .where((c) => c.historyStatus == HistoryStatus.dejaImprimee)
          .length;
      _showSnackBar(
        printed == 0
            ? 'Toutes les cartes sont inedites.'
            : '$printed carte(s) deja imprimee(s) : decision requise.',
      );
    } on HistoryUnavailableException catch (e) {
      _showSnackBar(e.message, isError: true);
    } finally {
      _setBusy(false);
    }
  }

  // ── Décisions ───────────────────────────────────────────────────────────

  Future<void> _askReprintReason(int index) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Motif de reimpression'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 200,
          decoration: const InputDecoration(
            hintText: 'Ex : carte perdue, erreur d\'impression...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Valider'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null) return;
    final error = _draft!.decide(
      index,
      CardDecision.reimprimer,
      reason: reason,
    );
    if (error != null) {
      _showSnackBar(error, isError: true);
      return;
    }
    setState(() {});
    _persist();
  }

  void _setDecision(int index, CardDecision decision) {
    final error = _draft!.decide(index, decision);
    if (error != null) {
      _showSnackBar(error, isError: true);
      return;
    }
    setState(() {});
    _persist();
  }

  // ── Cycle de vie du lot ─────────────────────────────────────────────────

  /// Exécute une étape serveur ; en cas d'échec (hors ligne, refus), le lot
  /// reste dans son dernier état confirmé par le serveur.
  Future<bool> _runStep(String message, Future<void> Function() step) async {
    _setBusy(true, message);
    try {
      await step();
      _persist();
      return true;
    } on BatchException catch (e) {
      if (e.conflicts.isNotEmpty) {
        setState(() => _draft!.invalidateHistory(e.conflicts));
      }
      _showSnackBar(e.message, isError: true);
      await _resyncWithServer();
      return false;
    } on AccessDeniedException catch (e) {
      _showSnackBar(e.message, isError: true);
      return false;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _submit() async {
    final draft = _draft!;
    await _runStep('Validation du lot par le serveur...', () async {
      final batchId = await _batches.submit(
        draft,
        batchId: _batchId ?? _requestedBatchId,
      );
      setState(() {
        _batchId = batchId;
        _status = BatchStatus.controle;
      });
    });
  }

  Future<void> _backToDraft() async {
    await _runStep('Retour en brouillon...', () async {
      await _batches.transition(_batchId!, _status, BatchStatus.brouillon);
      setState(() => _status = BatchStatus.brouillon);
    });
  }

  String _traceInfo() {
    final now = DateTime.now();
    final date =
        '${now.day.toString().padLeft(2, '0')}/'
        '${now.month.toString().padLeft(2, '0')}/${now.year}';
    final operator = AuthService.instance.currentUser?.username ?? 'inconnu';
    return 'Lot ${_batchId!} - $date - $operator';
  }

  Future<void> _preparePdf() async {
    final draft = _draft!;
    await _runStep('Generation du PDF...', () async {
      final files = draft.cardsToPrint.map((c) => File(c.sourcePath)).toList();
      final dir = await getApplicationDocumentsDirectory();
      final pdfFile = await PdfService.generateCardGridPdf(
        files,
        '${dir.path}/lot_${_batchId}_${DateTime.now().millisecondsSinceEpoch}.pdf',
        traceInfo: _traceInfo(),
      );
      final digest = sha256.convert(await pdfFile.readAsBytes()).toString();
      await _batches.transition(
        _batchId!,
        _status,
        BatchStatus.pdfPrepare,
        pdfSha256: digest,
      );
      setState(() {
        _pdfFile = pdfFile;
        _status = BatchStatus.pdfPrepare;
      });
    });
  }

  /// Copie le PDF du lot à l'endroit choisi par l'utilisateur (fenêtre
  /// « Enregistrer sous » d'Android, ex. Téléchargements). Le PDF généré est
  /// d'abord dans le dossier privé de l'app, invisible depuis « Fichiers ».
  /// Retourne l'emplacement choisi, ou `null` (annulation ou échec).
  Future<String?> _exportPdf() async {
    final pdf = _pdfFile;
    if (pdf == null || !pdf.existsSync()) {
      _showSnackBar(
        'PDF introuvable sur cet appareil : annulez le lot et recommencez.',
        isError: true,
      );
      return null;
    }
    try {
      final bytes = await pdf.readAsBytes();
      final target = await FilePicker.platform.saveFile(
        dialogTitle: 'Enregistrer le PDF du lot',
        fileName: 'lot_${_batchId!}.pdf',
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        bytes: bytes,
      );
      // Sur ordinateur, la fenêtre ne fait que choisir l'emplacement.
      if (target != null && !(Platform.isAndroid || Platform.isIOS)) {
        await File(target).writeAsBytes(bytes);
      }
      return target;
    } catch (_) {
      _showSnackBar("Enregistrement du PDF impossible.", isError: true);
      return null;
    }
  }

  /// « Enregistrer » : le lot ne passe à « enregistré localement » qu'une
  /// fois le PDF réellement enregistré là où l'utilisateur l'a choisi.
  Future<void> _saveLocally() async {
    final target = await _exportPdf();
    if (target == null) return;
    await _runStep('Enregistrement...', () async {
      await _batches.transition(
        _batchId!,
        _status,
        BatchStatus.enregistreLocal,
      );
      setState(() => _status = BatchStatus.enregistreLocal);
    });
    if (_status == BatchStatus.enregistreLocal) {
      _showSnackBar('PDF enregistre : $target');
    }
  }

  /// Nouvelle copie du PDF (ex. fichier perdu avant la confirmation) ; ne
  /// change pas l'état du lot.
  Future<void> _saveCopy() async {
    final target = await _exportPdf();
    if (target != null) _showSnackBar('Copie enregistree : $target');
  }

  Future<void> _sendToPrinter() async {
    final pdf = _pdfFile;
    if (pdf == null) return;
    final result = await SharePlus.instance.share(
      ShareParams(files: [XFile(pdf.path)], text: 'Lot ${_batchId!}'),
    );
    if (result.status == ShareResultStatus.dismissed) return;
    await _runStep("Envoi a l'imprimerie...", () async {
      await _batches.transition(
        _batchId!,
        _status,
        BatchStatus.envoyeImprimerie,
      );
      setState(() => _status = BatchStatus.envoyeImprimerie);
    });
  }

  Future<void> _confirmPrint() async {
    final draft = _draft!;
    final count = draft.cardsToPrint.length;
    // Reprise d'une confirmation par paquets : pas de nouvelle question.
    final sure = _status == BatchStatus.confirmationEnCours
        ? true
        : await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text("Confirmer l'impression"),
              content: Text(
                'Confirmez-vous que les $count carte(s) de ce lot ont bien ete '
                'imprimees ? Elles seront marquees comme imprimees dans '
                "l'historique. Cette action est definitive.",
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Annuler'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Confirmer'),
                ),
              ],
            ),
          );
    if (sure != true) return;

    ConfirmResult? result;
    await _runStep("Confirmation de l'impression...", () async {
      result = await _batches.confirm(_batchId!, _status);
    });
    final confirmed = result;
    if (confirmed == null || !mounted) return;

    if (!confirmed.ok) {
      if (confirmed.status == BatchStatus.brouillon) {
        // Rien n'a encore été confirmé : le lot est à revérifier.
        setState(() {
          _status = BatchStatus.brouillon;
          draft.invalidateHistory(confirmed.conflicts);
        });
        _persist();
        _showSnackBar(
          "Carte(s) imprimee(s) entre-temps par un autre lot : "
          "${confirmed.conflicts.map(CardIdentifier.labelOfKey).join(', ')}. "
          "Verifiez l'historique a nouveau.",
          isError: true,
        );
        return;
      }
      // Confirmation partielle : motif exigé pour les cartes en conflit.
      setState(() => _status = BatchStatus.confirmationEnCours);
      _persist();
      final reasons = await askConflictReasons(context, confirmed.conflicts);
      if (reasons == null || !mounted) return;
      final saved = await _runStep('Enregistrement des motifs...', () async {
        await _batches.resolveConflicts(_batchId!, reasons);
      });
      if (saved) await _confirmPrint();
      return;
    }

    setState(() => _status = BatchStatus.impressionConfirmee);
    final username = AuthService.instance.currentUser?.username ?? 'Inconnu';
    await DatabaseService.instance.logActivity(
      username,
      'Classement',
      'Lot ${_batchId!} confirme : ${confirmed.printed} carte(s), '
          '${confirmed.reprints} reimpression(s).',
      count: confirmed.printed,
    );
    _showSnackBar(
      'Impression confirmee : ${confirmed.printed} carte(s), '
      '${confirmed.reprints} reimpression(s).',
    );
  }

  /// Rapport final, en une opération, vers les destinataires autorisés.
  Future<void> _sendFinalReport() async {
    String? message;
    await _runStep('Envoi du rapport...', () async {
      message = await _batches.sendReport(_batchId!);
    });
    if (message != null) _showSnackBar(message!);
  }

  Future<void> _cancelBatch() async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Annuler le lot'),
        content: TextField(
          controller: controller,
          maxLength: 200,
          decoration: const InputDecoration(
            hintText: "Motif d'annulation (facultatif)",
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Retour'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Annuler le lot'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null) return;
    if (_batchId == null) {
      // Brouillon jamais envoyé au serveur : rien à tracer.
      await _store.clear();
      if (mounted) Navigator.of(context).pop();
      return;
    }
    await _runStep('Annulation...', () async {
      await _batches.transition(
        _batchId!,
        _status,
        BatchStatus.annule,
        reason: reason,
      );
      setState(() => _status = BatchStatus.annule);
    });
  }

  // ── Interface ───────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final draft = _draft;
    return Scaffold(
      appBar: AppBar(
        title: const Text("Lot de cartes d'etudiant"),
        actions: [
          if (!_status.isTerminal)
            IconButton(
              tooltip: 'Annuler le lot',
              icon: const Icon(Icons.cancel_outlined),
              onPressed: _isBusy ? null : _cancelBatch,
            ),
        ],
      ),
      body: Stack(
        children: [
          if (draft != null) _buildContent(draft),
          if (_isBusy)
            Container(
              color: Colors.black38,
              child: Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(_busyMessage, textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: draft == null ? null : _buildBottomBar(draft),
    );
  }

  Widget _buildContent(StudentBatchDraft draft) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        _buildStatusBanner(),
        const SizedBox(height: 12),
        Text(
          '${draft.cards.length} carte(s) importee(s)'
          '${draft.exactDuplicatesRemoved > 0 ? ' — ${draft.exactDuplicatesRemoved} doublon(s) exact(s) ecarte(s)' : ''}.\n'
          'Chaque carte est identifiee automatiquement par son fichier. '
          'Le matricule est facultatif : saisissez-le si possible, il '
          'detecte aussi une carte re-photographiee. Verifiez ensuite '
          "l'historique avant de generer le PDF.",
          style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < draft.cards.length; i++) _buildCardTile(draft, i),
      ],
    );
  }

  Widget _buildCardTile(StudentBatchDraft draft, int index) {
    final card = draft.cards[index];
    final removed = card.isRemoved;
    return Opacity(
      opacity: removed ? 0.5 : 1,
      child: Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildThumbnail(card.sourcePath),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      key: ValueKey('identifiant_$index'),
                      initialValue: card.identifierInput,
                      enabled: !removed && _isEditable,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                        labelText:
                            'Carte ${index + 1} — ${draft.idType.label} '
                            '(facultatif)',
                        helperText: card.identifierInput.trim().isEmpty
                            ? (card.fingerprint == null
                                  ? 'Fichier illisible : matricule obligatoire'
                                  : 'Identifiant automatique : '
                                        '${card.fingerprint!.label}')
                            : null,
                        errorText: card.identifierInput.isEmpty
                            ? null
                            : card.identifierError,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (value) {
                        setState(() => draft.setIdentifier(index, value));
                        _persist();
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _buildStatus(card),
              if (_isEditable) _buildDecisionButtons(index, card),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail(String path) {
    if (FileService.isPdf(path)) {
      return const SizedBox(
        width: 86,
        height: 54,
        child: Icon(Icons.picture_as_pdf, size: 36),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.file(
        File(path),
        width: 86,
        height: 54,
        fit: BoxFit.cover,
        cacheWidth: 200,
        errorBuilder: (_, _, _) => const SizedBox(
          width: 86,
          height: 54,
          child: Icon(Icons.broken_image_outlined),
        ),
      ),
    );
  }

  Widget _buildStatus(BatchCard card) {
    if (card.isRemoved) {
      return _chip(Icons.remove_circle_outline, 'Retiree du lot', Colors.grey);
    }
    switch (card.historyStatus) {
      case HistoryStatus.nonVerifie:
        return _chip(
          Icons.help_outline,
          'Historique non verifie',
          Colors.blueGrey,
        );
      case HistoryStatus.inedite:
        return _chip(
          Icons.fiber_new_outlined,
          'Inedite',
          Colors.green.shade700,
        );
      case HistoryStatus.dejaImprimee:
        final h = card.history!;
        final date = h.lastPrintedAt == null
            ? 'date inconnue'
            : '${h.lastPrintedAt!.day.toString().padLeft(2, '0')}/'
                  '${h.lastPrintedAt!.month.toString().padLeft(2, '0')}/'
                  '${h.lastPrintedAt!.year}';
        final text =
            'Deja imprimee ${h.printCount} fois — derniere le $date '
            'par ${h.lastPrintedByName}'
            '${card.decision == CardDecision.reimprimer ? '\nReimpression : ${card.reason}' : ''}';
        return _chip(Icons.warning_amber_rounded, text, Colors.orange.shade800);
    }
  }

  Widget _chip(IconData icon, String text, Color color) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: TextStyle(color: color, fontSize: 13)),
        ),
      ],
    );
  }

  Widget _buildDecisionButtons(int index, BatchCard card) {
    if (card.isRemoved) {
      return Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: () => _setDecision(index, CardDecision.aucune),
          child: const Text('Remettre dans le lot'),
        ),
      );
    }
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      children: [
        TextButton(
          onPressed: () => _setDecision(index, CardDecision.retirer),
          child: const Text('Retirer du lot'),
        ),
        if (card.historyStatus == HistoryStatus.dejaImprimee)
          OutlinedButton(
            onPressed: () => _askReprintReason(index),
            child: Text(
              card.decision == CardDecision.reimprimer
                  ? 'Modifier le motif'
                  : 'Reimprimer (motif)',
            ),
          ),
      ],
    );
  }

  Widget _buildStatusBanner() {
    final color = switch (_status) {
      BatchStatus.impressionConfirmee => Colors.green.shade700,
      BatchStatus.annule => Colors.grey.shade700,
      _ => Theme.of(context).colorScheme.primary,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        'Etat du lot : ${_status.label}'
        '${_batchId == null ? '' : '  ·  Lot ${_batchId!}'}',
        style: TextStyle(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }

  /// Boutons d'action selon l'état serveur du lot.
  List<Widget> _actionsForStatus(StudentBatchDraft draft, bool hasIssues) {
    final canCheck =
        draft.keysToCheck.isNotEmpty &&
        draft.cardsToPrint.every((c) => c.identifier != null) &&
        draft.duplicateIdentifiers.isEmpty;
    Widget primary(String label, IconData icon, VoidCallback? onPressed) =>
        ElevatedButton.icon(
          icon: Icon(icon),
          label: Text(label),
          onPressed: _isBusy ? null : onPressed,
        );
    Widget secondary(String label, IconData icon, VoidCallback? onPressed) =>
        OutlinedButton.icon(
          icon: Icon(icon),
          label: Text(label),
          onPressed: _isBusy ? null : onPressed,
        );

    return switch (_status) {
      BatchStatus.brouillon => [
        secondary(
          'Verifier',
          Icons.cloud_sync_outlined,
          canCheck ? _checkHistory : null,
        ),
        primary(
          'Valider le lot',
          Icons.fact_check_outlined,
          hasIssues ? null : _submit,
        ),
      ],
      BatchStatus.controle => [
        secondary('Modifier', Icons.edit_outlined, _backToDraft),
        primary('Preparer le PDF', Icons.picture_as_pdf, _preparePdf),
      ],
      BatchStatus.pdfPrepare => [
        secondary('Enregistrer', Icons.save_alt, _saveLocally),
        primary("Envoyer a l'imprimerie", Icons.send, _sendToPrinter),
      ],
      BatchStatus.enregistreLocal || BatchStatus.envoyeImprimerie => [
        if (_pdfFile != null)
          secondary('Enregistrer une copie', Icons.save_alt, _saveCopy),
        primary("Confirmer l'impression", Icons.verified, _confirmPrint),
      ],
      BatchStatus.confirmationEnCours => [
        primary('Reprendre la confirmation', Icons.verified, _confirmPrint),
      ],
      BatchStatus.impressionConfirmee || BatchStatus.annule => [
        if (_batchId != null)
          secondary(
            'Envoyer le rapport',
            Icons.outgoing_mail,
            _sendFinalReport,
          ),
        primary('Fermer', Icons.check, () => Navigator.of(context).pop()),
      ],
    };
  }

  Widget _buildBottomBar(StudentBatchDraft draft) {
    final issues = _isEditable ? draft.blockingIssues() : const <String>[];
    final actions = _actionsForStatus(draft, issues.isNotEmpty);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (issues.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  issues.length == 1
                      ? issues.first
                      : '${issues.first} (+${issues.length - 1} autre(s))',
                  style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                ),
              ),
            Row(
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(child: actions[i]),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
