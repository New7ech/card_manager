import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

import 'conflict_reasons_dialog.dart';
import 'reason_dialog.dart';

import '../core/services/auth_service.dart';
import '../core/services/batch_service.dart';
import '../core/services/batch_state.dart';
import '../core/services/card_identifier.dart';
import '../core/services/card_text_reader.dart';
import '../core/services/database_service.dart';
import '../core/services/file_service.dart';
import '../core/services/private_pdfs.dart';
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
  /// Nouvelles images importées (nouveau lot). Sur le web, leur chemin est
  /// une adresse `blob:` lisible par [XFile] pendant la session.
  final List<XFile> files;

  /// Brouillon sauvegardé à reprendre (à la place de [files]).
  final SavedStudentDraft? saved;

  /// Injectable pour les tests ; par défaut, lecture Firestore côté serveur.
  final PrintHistoryService? historyService;

  /// Injectable pour les tests ; par défaut, transactions Firestore.
  final BatchService? batchService;

  /// Injectable pour les tests ; par défaut, dossier de l'application.
  final StudentDraftStore? draftStore;

  /// Injectable pour les tests ; par défaut, OCR natif Android.
  final Future<DetectedCard?> Function(String path)? textReader;

  /// Dossier où sont rangées les cartes déjà imprimées retirées du lot.
  static const alreadyPrintedFolder = 'deja_imprimee';

  const StudentBatchScreen({
    super.key,
    this.files = const [],
    this.saved,
    this.historyService,
    this.batchService,
    this.draftStore,
    this.textReader,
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
  // PDF du lot : fichier du dossier de l'app (Android) ou contenu en mémoire
  // (web, perdu à la fermeture de l'onglet).
  XFile? _pdfFile;

  // Cartes déjà copiées (sans déplacement) dans « deja_imprimee » : pas de
  // seconde copie si le lot est revalidé.
  final Set<String> _sortedCopies = {};

  /// Carte déjà imprimée retirée et rangée dans « deja_imprimee » : elle
  /// sort de l'ensemble affiché, comme les doublons exacts écartés (elle
  /// reste tracée dans le lot comme carte retirée).
  bool _isSorted(BatchCard c) =>
      c.isRemoved &&
      (FileService.isInFolder(
            c.sourcePath,
            StudentBatchScreen.alreadyPrintedFolder,
          ) ||
          _sortedCopies.contains(c.sourcePath));

  PrintHistoryService get _history =>
      widget.historyService ?? PrintHistoryService.instance;

  BatchService get _batches => widget.batchService ?? BatchService.instance;

  late final StudentDraftStore _store =
      widget.draftStore ?? StudentDraftStore.instance;

  /// Réimpressions que l'organisation doit approuver avant le PDF.
  ReprintApproval _approval = const ReprintApproval();

  bool get _isEditable => _status == BatchStatus.brouillon;

  @override
  void initState() {
    super.initState();
    _store; // Fixé dès l'ouverture : brouillon du compte courant.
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
    await _readCardTexts(draft);
    if (!mounted) return;
    setState(() {
      _draft = draft;
      _isBusy = false;
    });
    _persist();
  }

  /// Lit l'INE sur chaque carte (OCR de la photo ou du PDF) : il devient
  /// l'identifiant, plus fiable que l'empreinte (une carte re-photographiée
  /// garde le même INE). Rien de lu : l'empreinte reste l'identifiant.
  Future<void> _readCardTexts(StudentBatchDraft draft) async {
    final read = widget.textReader ?? CardTextReader.read;
    final total = draft.cards.length;
    for (var i = 0; i < total; i++) {
      if (!mounted) return;
      _setBusy(true, "Lecture de l'INE sur les cartes : ${i + 1} / $total...");
      try {
        draft.setDetected(i, await read(draft.cards[i].sourcePath));
      } catch (_) {
        // Lecture impossible : identifiant par empreinte.
      }
    }
  }

  /// Identifiant automatique de chaque carte : empreinte SHA-256 du fichier
  /// (aucune saisie). Un fichier illisible reste sans identifiant : un
  /// matricule devra alors être saisi.
  Future<void> _computeFingerprints(StudentBatchDraft draft) async {
    for (var i = 0; i < draft.cards.length; i++) {
      try {
        final hash = await HashService.calculateSha256(
          XFile(draft.cards[i].sourcePath),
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
      _pdfFile = pdf != null && !kIsWeb && File(pdf).existsSync()
          ? XFile(pdf)
          : null;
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
    // Lot terminé ou à refaire : le PDF (photos de cartes) ne sert plus.
    if (_status.isTerminal || _status == BatchStatus.brouillon) {
      final pdf = _pdfFile;
      _pdfFile = null;
      if (!kIsWeb) PrivatePdfs.instance.delete(pdf?.path);
    }
    final Future<void> operation = _status.isTerminal
        ? _store.clear()
        : _store.save(
            draft,
            batchId: _batchId,
            pendingBatchId: _requestedBatchId,
            status: _status,
            pdfPath: kIsWeb ? null : _pdfFile?.path,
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
    } catch (e) {
      debugPrint('Verification de l\'historique en echec : $e');
      _showSnackBar(
        "Verification impossible : rien n'est declare inedit. "
        'Reessayez une fois connecte.',
        isError: true,
      );
    } finally {
      _setBusy(false);
    }
  }

  // ── Décisions ───────────────────────────────────────────────────────────

  Future<void> _askReprintReason(int index) async {
    final reason = await askReason(
      context,
      title: 'Motif de reimpression',
      hint: "Ex : carte perdue, erreur d'impression...",
    );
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
    } catch (e) {
      // Erreur locale (génération du PDF, lecture d'une image…) : jamais
      // silencieuse, l'opérateur doit savoir que l'étape n'a pas abouti.
      debugPrint('Etape « $message » en echec : $e');
      _showSnackBar('Etape impossible : $e', isError: true);
      return false;
    } finally {
      _setBusy(false);
    }
  }

  /// Range les images des cartes déjà imprimées retirées du lot dans un
  /// dossier « deja_imprimee », comme le tri des doublons : déplacées à côté
  /// des originaux si l'accès à tous les fichiers est accordé, sinon copiées
  /// dans le stockage externe de l'application. Retourne un message de bilan,
  /// ou `null` s'il n'y avait rien à ranger.
  Future<String?> _sortRemovedAlreadyPrinted(StudentBatchDraft draft) async {
    if (kIsWeb) return null;
    final cards = draft.removedAlreadyPrinted
        .where((c) => !_isSorted(c))
        .toList();
    if (cards.isEmpty) return null;

    _setBusy(true, 'Rangement de ${cards.length} carte(s) deja imprimee(s)...');
    try {
      final isMobile = Platform.isAndroid || Platform.isIOS;
      final fullAccess =
          Platform.isAndroid &&
          await Permission.manageExternalStorage.isGranted;
      // Image importée depuis la galerie : copie privée de l'application,
      // inutile de la déplacer sur place.
      bool inPlace(BatchCard c) =>
          !isMobile || (fullAccess && c.sourcePath.startsWith('/storage/'));

      // Regroupement par dossier de destination.
      final groups = <String, List<BatchCard>>{};
      final copied = <BatchCard>{};
      Directory? fallback;
      for (final card in cards) {
        Directory parent;
        if (inPlace(card)) {
          parent = File(card.sourcePath).parent;
        } else {
          fallback ??= Platform.isAndroid
              ? (await getExternalStorageDirectory() ??
                    await getApplicationDocumentsDirectory())
              : await getApplicationDocumentsDirectory();
          parent = fallback;
          copied.add(card);
        }
        groups.putIfAbsent(parent.path, () => []).add(card);
      }

      var moved = 0;
      final errors = <String>[];
      final folders = <String>{};
      for (final entry in groups.entries) {
        final isCopy = copied.contains(entry.value.first);
        final result = await FileService.moveFilesToFolder(
          entry.value.map((c) => File(c.sourcePath)).toList(),
          targetParent: Directory(entry.key),
          folderName: StudentBatchScreen.alreadyPrintedFolder,
          deleteOriginal: !isCopy,
        );
        moved += result.moved;
        errors.addAll(result.errors);
        if (result.moved > 0) folders.add(result.folderPath);
        for (final card in entry.value) {
          final newPath = result.newPaths[card.sourcePath];
          if (newPath == null) continue;
          if (isCopy) {
            _sortedCopies.add(card.sourcePath);
          } else {
            card.sourcePath = newPath;
          }
        }
      }
      if (mounted) setState(() {});
      _persist();

      final username = AuthService.instance.currentUser?.username ?? 'Inconnu';
      if (moved > 0) {
        await DatabaseService.instance.logActivity(
          username,
          'Rangement',
          '$moved carte(s) deja imprimee(s) retiree(s) rangee(s) dans : '
              '${folders.join(', ')}',
          count: moved,
        );
      }
      return '$moved carte(s) deja imprimee(s) rangee(s) dans '
          '${folders.isEmpty ? StudentBatchScreen.alreadyPrintedFolder : folders.join(', ')}'
          '${errors.isEmpty ? '.' : ' — echecs : ${errors.join('; ')}'}';
    } catch (e) {
      debugPrint('Rangement des cartes deja imprimees en echec : $e');
      return 'Rangement des cartes deja imprimees impossible : $e';
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _submit() async {
    final draft = _draft!;
    final sortMessage = await _sortRemovedAlreadyPrinted(draft);
    final submitted = await _runStep(
      'Validation du lot par le serveur...',
      () async {
        final batchId = await _batches.submit(
          draft,
          batchId: _batchId ?? _requestedBatchId,
        );
        setState(() {
          _batchId = batchId;
          _status = BatchStatus.controle;
          _approval = const ReprintApproval();
        });
      },
    );
    if (submitted && draft.reprintCount > 0) {
      // Informe tout de suite d'une attente ; revérifié avant le PDF.
      try {
        final approval = await _batches.fetchApproval(_batchId!);
        if (mounted) setState(() => _approval = approval);
      } on BatchException {
        // Relu par « Préparer le PDF ».
      }
    }
    // En cas d'échec, le message d'erreur de la validation reste affiché.
    if (submitted && sortMessage != null) _showSnackBar(sortMessage);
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
      final approval = await _batches.fetchApproval(_batchId!);
      setState(() => _approval = approval);
      if (approval.isBlocked) {
        throw const BatchException(
          "Des reimpressions attendent l'accord d'un administrateur.",
        );
      }
      final files = draft.cardsToPrint.map((c) => XFile(c.sourcePath)).toList();
      final bytes = await PdfService.generateCardGridPdf(
        files,
        traceInfo: _traceInfo(),
      );
      final fileName =
          'lot_${_batchId}_${DateTime.now().millisecondsSinceEpoch}.pdf';
      final XFile pdfFile;
      if (kIsWeb) {
        pdfFile = XFile.fromData(
          bytes,
          name: fileName,
          mimeType: 'application/pdf',
        );
      } else {
        final file = await PrivatePdfs.instance.write(fileName, bytes);
        pdfFile = XFile(file.path);
      }
      final digest = sha256.convert(bytes).toString();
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

  bool _pdfAvailable() {
    final pdf = _pdfFile;
    if (pdf != null && (kIsWeb || File(pdf.path).existsSync())) return true;
    _showSnackBar(
      'PDF introuvable sur cet appareil : annulez le lot et recommencez.',
      isError: true,
    );
    return false;
  }

  /// Copie le PDF du lot à l'endroit choisi par l'utilisateur (fenêtre
  /// « Enregistrer sous » d'Android, ex. Téléchargements). Le PDF généré est
  /// d'abord dans le dossier privé de l'app, invisible depuis « Fichiers ».
  /// Retourne l'emplacement choisi, ou `null` (annulation ou échec).
  Future<String?> _exportPdf() async {
    if (!_pdfAvailable()) return null;
    final pdf = _pdfFile!;
    if (kIsWeb) {
      // Navigateur : téléchargement direct (dossier Téléchargements).
      try {
        final name = 'lot_${_batchId!}.pdf';
        await XFile.fromData(
          await pdf.readAsBytes(),
          name: name,
          mimeType: 'application/pdf',
        ).saveTo(name);
        return 'Telechargements/$name';
      } catch (_) {
        _showSnackBar("Telechargement du PDF impossible.", isError: true);
        return null;
      }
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

  /// Trace la sortie AVANT que le PDF quitte l'application. `false` : rien
  /// n'est tracé (hors ligne, refus), le fichier ne sort pas.
  Future<bool> _traceExport(String channel) => _runStep(
    'Enregistrement de la sortie...',
    () => _batches.recordExport(_batchId!, channel: channel),
  );

  /// « Enregistrer » : le lot ne passe à « enregistré localement » qu'une
  /// fois le PDF réellement enregistré là où l'utilisateur l'a choisi.
  Future<void> _saveLocally() async {
    if (!_pdfAvailable() || !await _traceExport('enregistrement')) return;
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
    if (!_pdfAvailable() || !await _traceExport('copie')) return;
    final target = await _exportPdf();
    if (target != null) _showSnackBar('Copie enregistree : $target');
  }

  Future<void> _sendToPrinter() async {
    if (!_pdfAvailable() || !await _traceExport('partage')) return;
    final pdf = _pdfFile!;
    final ShareResult result;
    try {
      result = await SharePlus.instance.share(
        ShareParams(files: [pdf], text: 'Lot ${_batchId!}'),
      );
    } catch (_) {
      // Navigateur sans partage de fichiers (fréquent sur ordinateur).
      _showSnackBar(
        'Partage indisponible sur cet appareil : utilisez « Enregistrer » '
        "puis transmettez le PDF a l'imprimerie.",
        isError: true,
      );
      return;
    }
    if (result.status == ShareResultStatus.dismissed) return;
    if (result.status == ShareResultStatus.unavailable && kIsWeb) {
      _showSnackBar(
        'Partage indisponible dans ce navigateur : utilisez « Enregistrer » '
        "puis transmettez le PDF a l'imprimerie.",
        isError: true,
      );
      return;
    }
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
    final reason = await askReason(
      context,
      title: 'Annuler le lot',
      hint: 'Motif (obligatoire si le PDF est sorti)',
      cancelLabel: 'Retour',
      confirmLabel: 'Annuler le lot',
    );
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
    final sortedCount = draft.cards.where(_isSorted).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        _buildStatusBanner(),
        if (_status == BatchStatus.controle && _approval.isBlocked)
          _buildApprovalNotice(),
        const SizedBox(height: 12),
        Text(
          '${draft.cards.length - sortedCount} carte(s) dans le lot'
          '${draft.exactDuplicatesRemoved > 0 ? ' — ${draft.exactDuplicatesRemoved} doublon(s) exact(s) ecarte(s)' : ''}'
          '${sortedCount > 0 ? ' — $sortedCount deja imprimee(s) rangee(s) dans « ${StudentBatchScreen.alreadyPrintedFolder} »' : ''}.\n'
          "Chaque carte est identifiee automatiquement par son INE (lu sur "
          "la carte, avec l'emetteur et l'annee ou la date de delivrance), "
          "ou a defaut par son fichier. Le matricule est facultatif : "
          "saisissez-le si l'INE n'a pas ete lu. Verifiez ensuite "
          "l'historique avant de generer le PDF.",
          style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < draft.cards.length; i++)
          if (!_isSorted(draft.cards[i])) _buildCardTile(draft, i),
      ],
    );
  }

  Widget _buildApprovalNotice() {
    String label(String key) => CardIdentifier.labelOfKey(key);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: _chip(
        Icons.hourglass_top,
        [
          if (_approval.pending.isNotEmpty)
            "En attente d'un administrateur : "
                '${_approval.pending.map(label).join(', ')}.',
          for (final e in _approval.refused.entries)
            'Reimpression refusee : ${label(e.key)} (${e.value}).',
          'Touchez « Preparer le PDF » pour actualiser, ou « Modifier » pour '
              'retirer ces cartes et continuer.',
        ].join('\n'),
        Colors.orange.shade800,
      ),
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
                            ? _automaticHelp(card)
                            : null,
                        helperMaxLines: 3,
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
              if (card.replacedReading != null) ...[
                _chip(
                  Icons.compare_arrows,
                  'Numero saisi different du numero lu '
                  '(${card.replacedReading}) : verifiez. '
                  "L'ecart sera signale a l'administrateur.",
                  Colors.red.shade800,
                ),
                const SizedBox(height: 6),
              ],
              _buildStatus(card),
              if (_isEditable) _buildDecisionButtons(index, card),
            ],
          ),
        ),
      ),
    );
  }

  /// Explication de l'identifiant automatique d'une carte.
  String _automaticHelp(BatchCard card) {
    final detected = card.detected;
    final fromIne = detected?.identifier;
    if (fromIne != null) {
      return 'Identifiant automatique (INE lu) : ${detected!.issuer} · '
          '${detected.period} · ${detected.ine}';
    }
    if (card.fingerprint == null) {
      return 'Fichier illisible : matricule obligatoire';
    }
    final fallback = 'Identifiant automatique : ${card.fingerprint!.label}';
    // INE lu mais sans année ni date : un renouvellement serait confondu
    // avec une réimpression, l'empreinte reste l'identifiant.
    return detected == null
        ? fallback
        : '$fallback (INE ${detected.ine} lu, annee/date introuvable)';
  }

  Widget _buildThumbnail(String path) {
    if (FileService.isPdf(path)) {
      return const SizedBox(
        width: 86,
        height: 54,
        child: Icon(Icons.picture_as_pdf, size: 36),
      );
    }
    Widget broken(_, _, _) => const SizedBox(
      width: 86,
      height: 54,
      child: Icon(Icons.broken_image_outlined),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      // Web : adresse `blob:` de l'image importée dans le navigateur.
      child: kIsWeb
          ? Image.network(
              path,
              width: 86,
              height: 54,
              fit: BoxFit.cover,
              cacheWidth: 200,
              errorBuilder: broken,
            )
          : Image.file(
              File(path),
              width: 86,
              height: 54,
              fit: BoxFit.cover,
              cacheWidth: 200,
              errorBuilder: broken,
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
