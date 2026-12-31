import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/services/file_service.dart';
import '../core/services/group_print_order.dart';
import '../core/services/group_print_receipts.dart';
import '../core/services/hash_service.dart';
import '../core/services/payment_gateway.dart';
import '../core/services/pdf_service.dart';
import '../core/services/private_pdfs.dart';

/// Impression groupée des étudiants, sans compte : le responsable du groupe
/// rassemble les cartes de ses camarades, paie 125 FCFA par carte, puis
/// enregistre ou partage la planche PDF pour l'imprimerie.
///
/// Le PDF n'est produit qu'après le paiement ([GroupPrintOrder.canDeliverPdf]),
/// puis gardé sur le téléphone avec son reçu ([GroupPrintReceiptStore]) : le
/// groupe le retrouve s'il quitte l'écran et revient.
class GroupPrintScreen extends StatefulWidget {
  const GroupPrintScreen({
    super.key,
    this.gateway,
    this.pickFiles,
    this.receiptStore,
    this.buildPdf,
  });

  /// Moyen de paiement ; par défaut le paiement de test (aucun débit).
  final PaymentGateway? gateway;

  /// Sélection des fichiers (injectable pour les tests).
  final Future<List<XFile>?> Function()? pickFiles;

  /// Reçus gardés sur le téléphone (injectable pour les tests).
  final GroupPrintReceiptStore? receiptStore;

  /// Fabrication du PDF (injectable pour les tests).
  final Future<Uint8List> Function(List<XFile> files, String traceInfo)?
  buildPdf;

  @override
  State<GroupPrintScreen> createState() => _GroupPrintScreenState();
}

class _GroupPrintScreenState extends State<GroupPrintScreen> {
  late final PaymentGateway _gateway = widget.gateway ?? TestPaymentGateway();
  late GroupPrintOrder _order = _newOrder();

  late final GroupPrintReceiptStore _store =
      widget.receiptStore ?? GroupPrintReceiptStore.instance;

  bool _busy = false;
  String? _busyLabel;
  Uint8List? _pdfBytes;
  bool _pdfDelivered = false;

  /// Reçu de la commande en cours, une fois gardé sur le téléphone.
  GroupPrintReceipt? _currentReceipt;

  /// PDF payés lors de visites précédentes, encore sur le téléphone.
  List<GroupPrintReceipt> _savedReceipts = const [];

  @override
  void initState() {
    super.initState();
    _loadReceipts();
  }

  Future<void> _loadReceipts() async {
    try {
      final receipts = await _store.list();
      if (mounted) setState(() => _savedReceipts = receipts);
    } catch (e) {
      debugPrint('Reçus illisibles : $e');
    }
  }

  static GroupPrintOrder _newOrder() => GroupPrintOrder(
    reference: GroupPrintOrder.newReference(DateTime.now()),
  );

  String get _fileName => 'impression_groupee_${_order.reference}.pdf';

  // ── Cartes ────────────────────────────────────────────────────────────

  Future<void> _addCards() async {
    final pick = widget.pickFiles ?? FileService.pickCardFiles;
    List<XFile>? picked;
    try {
      picked = await pick();
    } catch (e) {
      _showSnackBar('Sélection impossible : $e', isError: true);
      return;
    }
    final List<XFile> files = picked ?? const [];
    if (files.isEmpty) return;
    await _run('Vérification des cartes...', () async {
      final cards = <GroupPrintCard>[];
      for (final file in files) {
        cards.add(
          GroupPrintCard(
            file: file,
            fingerprint: await HashService.calculateSha256(file),
          ),
        );
      }
      final result = _order.addCards(cards);
      if (result.duplicates > 0) {
        _showSnackBar(
          '${result.added} carte(s) ajoutée(s), ${result.duplicates} '
          'doublon(s) écarté(s).',
        );
      }
    });
  }

  void _removeCard(GroupPrintCard card) {
    setState(() => _order.removeCard(card.fingerprint));
  }

  // ── Paiement ──────────────────────────────────────────────────────────

  Future<void> _pay() async {
    if (!_order.canPay) return;
    setState(_order.startPayment);
    final outcome = _gateway.isTestMode ? await _askTestOutcome() : null;
    if (_gateway.isTestMode && outcome == null) {
      setState(_order.cancelPayment);
      return;
    }
    await _run('Paiement en cours...', () async {
      final result = await _gateway.pay(
        PaymentRequest(
          reference: _order.reference,
          amountFcfa: _order.totalFcfa,
          description:
              'Impression groupée : ${_order.cardCount} carte(s) à '
              '${GroupPrintPricing.pricePerCardFcfa} FCFA',
        ),
        outcome: outcome,
      );
      if (result.isSuccess) {
        _order.markPaid(
          transactionId: result.transactionId!,
          amountFcfa: _order.totalFcfa,
          testMode: _gateway.isTestMode,
        );
        _showSnackBar(
          await _keepPaidPdf()
              ? 'Paiement reçu. Le PDF est gardé sur ce téléphone.'
              : 'Paiement reçu. Enregistrez le PDF avant de quitter cet écran.',
        );
      } else {
        _order.cancelPayment();
        _showSnackBar(
          result.message ?? 'Paiement annulé.',
          isError: result.outcome == PaymentOutcome.refuse,
        );
      }
    });
  }

  /// Écran de simulation du mode test : rien n'est débité.
  Future<PaymentOutcome?> _askTestOutcome() => showDialog<PaymentOutcome>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Paiement en mode test'),
      content: Text(
        'Aucun argent réel ne sera débité.\n\n'
        'Référence : ${_order.reference}\n'
        '${_order.cardCount} carte(s) × '
        '${GroupPrintPricing.format(GroupPrintPricing.pricePerCardFcfa)} = '
        '${GroupPrintPricing.format(_order.totalFcfa)}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, PaymentOutcome.refuse),
          child: const Text('Simuler un refus'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, PaymentOutcome.reussi),
          child: const Text('Simuler le paiement'),
        ),
      ],
    ),
  );

  // ── PDF (après paiement seulement) ────────────────────────────────────

  static Future<Uint8List> _defaultBuildPdf(List<XFile> files, String trace) =>
      PdfService.generateCardGridPdf(files, traceInfo: trace);

  Future<Uint8List> _paidPdf() async {
    if (!_order.canDeliverPdf) {
      throw StateError('Le PDF est délivré après le paiement.');
    }
    final build = widget.buildPdf ?? _defaultBuildPdf;
    return _pdfBytes ??= await build(
      _order.cards.map((c) => c.file).toList(),
      _order.traceInfo(),
    );
  }

  /// Juste après le paiement : produit le PDF et le garde sur le téléphone
  /// avec son reçu. `false` si rien n'a pu être gardé (version web, erreur).
  Future<bool> _keepPaidPdf() async {
    if (!_store.isAvailable) return false;
    try {
      final bytes = await _paidPdf();
      final receipt = await _store.save(
        reference: _order.reference,
        cardCount: _order.cardCount,
        amountFcfa: _order.paidAmountFcfa!,
        transactionId: _order.transactionId!,
        testMode: _order.paidInTestMode,
        pdfBytes: bytes,
      );
      _currentReceipt = receipt;
      return receipt != null;
    } catch (e) {
      debugPrint('PDF payé non gardé : $e');
      return false;
    }
  }

  Future<void> _savePdf() async {
    if (!_order.canDeliverPdf) return;
    Uint8List? bytes;
    await _run('Préparation du PDF...', () async => bytes = await _paidPdf());
    if (bytes == null) return;
    if (await _saveBytes(bytes!, _fileName) && mounted) {
      setState(() => _pdfDelivered = true);
    }
  }

  /// Copie le PDF à l'endroit choisi (Téléchargements sur le web).
  Future<bool> _saveBytes(Uint8List bytes, String fileName) async {
    String? target;
    await _run('Enregistrement du PDF...', () async {
      if (kIsWeb) {
        await XFile.fromData(
          bytes,
          name: fileName,
          mimeType: 'application/pdf',
        ).saveTo(fileName);
        target = 'Téléchargements/$fileName';
        return;
      }
      target = await FilePicker.platform.saveFile(
        dialogTitle: 'Enregistrer le PDF du groupe',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        bytes: bytes,
      );
      // Sur ordinateur, la fenêtre ne fait que choisir l'emplacement.
      if (target != null && !(Platform.isAndroid || Platform.isIOS)) {
        await File(target!).writeAsBytes(bytes);
      }
    });
    if (target == null) return false;
    _showSnackBar('PDF enregistré : $target');
    return true;
  }

  Future<void> _sharePdf() async {
    if (!_order.canDeliverPdf) return;
    XFile? pdf;
    await _run('Préparation du PDF...', () async {
      final bytes = await _paidPdf();
      final kept = _currentReceipt;
      if (kept != null) {
        pdf = XFile(kept.pdfPath);
      } else if (kIsWeb) {
        pdf = XFile.fromData(
          bytes,
          name: _fileName,
          mimeType: 'application/pdf',
        );
      } else {
        final file = await PrivatePdfs.instance.write(_fileName, bytes);
        pdf = XFile(file.path);
      }
    });
    if (pdf == null) return;
    if (await _shareFile(pdf!, _order.reference) && mounted) {
      setState(() => _pdfDelivered = true);
    }
  }

  Future<bool> _shareFile(XFile pdf, String reference) async {
    try {
      final result = await SharePlus.instance.share(
        ShareParams(files: [pdf], text: 'Impression groupée $reference'),
      );
      if (result.status == ShareResultStatus.unavailable) {
        _showShareUnavailable();
      }
      return result.status == ShareResultStatus.success;
    } catch (_) {
      _showShareUnavailable();
      return false;
    }
  }

  // ── PDF payés lors d'une visite précédente ────────────────────────────

  Future<void> _saveReceipt(GroupPrintReceipt receipt) async {
    Uint8List? bytes;
    await _run(
      'Lecture du PDF...',
      () async => bytes = Uint8List.fromList(await _store.readPdf(receipt)),
    );
    if (bytes != null) await _saveBytes(bytes!, receipt.fileName);
  }

  Future<void> _shareReceipt(GroupPrintReceipt receipt) =>
      _shareFile(XFile(receipt.pdfPath), receipt.reference);

  Future<void> _deleteReceipt(GroupPrintReceipt receipt) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Retirer ce PDF du téléphone ?'),
        content: Text(
          'Le PDF payé ${receipt.reference} sera effacé de ce téléphone. '
          "Enregistrez-le d'abord si vous ne l'avez pas encore imprimé.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Garder'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Retirer'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run('Suppression...', () => _store.delete(receipt));
    await _loadReceipts();
  }

  void _showShareUnavailable() => _showSnackBar(
    'Partage indisponible sur cet appareil : utilisez « Enregistrer le PDF » '
    "puis transmettez-le à l'imprimerie.",
    isError: true,
  );

  void _startNewOrder() {
    setState(() {
      _order = _newOrder();
      _pdfBytes = null;
      _pdfDelivered = false;
      _currentReceipt = null;
    });
    _loadReceipts();
  }

  // ── Outils ────────────────────────────────────────────────────────────

  Future<void> _run(String label, Future<void> Function() step) async {
    setState(() {
      _busy = true;
      _busyLabel = label;
    });
    try {
      await step();
    } catch (e) {
      _showSnackBar('Erreur : $e', isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyLabel = null;
        });
      }
    }
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Colors.red.shade700 : null,
        ),
      );
  }

  /// Quitter fait perdre la liste ; après paiement, seulement si le PDF n'a
  /// pu être ni gardé sur le téléphone ni enregistré.
  bool get _leavingLosesWork =>
      _order.cardCount > 0 &&
      !(_order.isPaid && (_currentReceipt != null || _pdfDelivered));

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Quitter ?'),
        content: Text(
          _order.isPaid
              ? "Le PDF payé n'a pas encore été enregistré. Il sera perdu."
              : 'Les cartes ajoutées seront perdues.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Rester'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Quitter'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.of(context).pop();
  }

  // ── Interface ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_leavingLosesWork,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Impression groupée')),
        body: Column(
          children: [
            if (_gateway.isTestMode)
              Container(
                width: double.infinity,
                color: Colors.amber.shade200,
                padding: const EdgeInsets.all(8),
                child: const Text(
                  'MODE TEST : aucun vrai paiement, rien n’est débité.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            if (_busy) LinearProgressIndicator(semanticsLabel: _busyLabel),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  ..._receiptSection(),
                  _explanation(),
                  const SizedBox(height: 12),
                  ..._cardTiles(),
                  const SizedBox(height: 12),
                  _totalCard(scheme),
                  const SizedBox(height: 12),
                  if (_order.isPaid) ..._deliveryButtons() else _payButton(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// PDF déjà payés, encore sur le téléphone (hors commande en cours).
  List<Widget> _receiptSection() {
    final receipts = _savedReceipts
        .where((r) => r.reference != _order.reference)
        .toList();
    if (receipts.isEmpty) return const [];
    return [
      const Text(
        'PDF déjà payés sur ce téléphone',
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
      for (final receipt in receipts)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  receipt.reference,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(
                  '${receipt.cardCount} carte(s) · '
                  '${GroupPrintPricing.format(receipt.amountFcfa)}'
                  '${receipt.testMode ? ' · paiement test' : ''} · '
                  '${_date(receipt.paidAt)}',
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: _busy ? null : () => _saveReceipt(receipt),
                      icon: const Icon(Icons.download),
                      label: const Text('Enregistrer'),
                    ),
                    TextButton.icon(
                      onPressed: _busy ? null : () => _shareReceipt(receipt),
                      icon: const Icon(Icons.share),
                      label: const Text('Envoyer'),
                    ),
                    TextButton.icon(
                      onPressed: _busy ? null : () => _deleteReceipt(receipt),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Retirer'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      const SizedBox(height: 16),
    ];
  }

  static String _date(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}h${two(d.minute)}';
  }

  Widget _explanation() => const Card(
    child: Padding(
      padding: EdgeInsets.all(16),
      child: Text(
        'Rassemblez les cartes de votre groupe (par exemple 7 à 10 '
        'étudiants) : photos ou PDF reçus de vos camarades. L’application '
        'écarte les doublons et les place sur des planches A4 (10 cartes '
        'par page).\n\n'
        'Le PDF est disponible après le paiement de '
        '${GroupPrintPricing.pricePerCardFcfa} FCFA par carte. Apportez-le '
        'ensuite à l’imprimerie.',
      ),
    ),
  );

  List<Widget> _cardTiles() {
    if (_order.cardCount == 0) {
      return [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Text(
            'Aucune carte pour le moment.',
            textAlign: TextAlign.center,
          ),
        ),
        if (_order.canEditCards) _addButton(),
      ];
    }
    return [
      for (final (index, card) in _order.cards.indexed)
        ListTile(
          leading: CircleAvatar(child: Text('${index + 1}')),
          title: Text(card.name, overflow: TextOverflow.ellipsis),
          trailing: _order.canEditCards
              ? IconButton(
                  tooltip: 'Retirer',
                  icon: const Icon(Icons.close),
                  onPressed: _busy ? null : () => _removeCard(card),
                )
              : Icon(
                  FileService.isPdf(card.name)
                      ? Icons.picture_as_pdf
                      : Icons.image,
                ),
        ),
      if (_order.canEditCards) _addButton(),
    ];
  }

  Widget _addButton() => OutlinedButton.icon(
    onPressed: _busy ? null : _addCards,
    icon: const Icon(Icons.add_photo_alternate_outlined),
    label: const Text('Ajouter des cartes'),
  );

  Widget _totalCard(ColorScheme scheme) {
    final paid = _order.isPaid;
    return Card(
      color: paid ? const Color(0xFFD1FAE5) : scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_order.cardCount} carte(s) × '
              '${GroupPrintPricing.format(GroupPrintPricing.pricePerCardFcfa)}',
            ),
            const SizedBox(height: 4),
            Text(
              'Total : ${GroupPrintPricing.format(_order.totalFcfa)}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            if (paid) ...[
              const SizedBox(height: 8),
              Text(
                _order.paidInTestMode
                    ? 'Payé (simulation, mode test)'
                    : 'Payé',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Text('Reçu : ${_order.transactionId}'),
              if (_currentReceipt != null)
                const Text(
                  'PDF gardé sur ce téléphone : vous le retrouverez ici '
                  'en revenant.',
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _payButton() => SizedBox(
    height: 52,
    child: FilledButton.icon(
      onPressed: _busy || !_order.canPay ? null : _pay,
      icon: const Icon(Icons.lock_outline),
      label: Text(
        _order.cardCount == 0
            ? 'Payer et obtenir le PDF'
            : 'Payer ${GroupPrintPricing.format(_order.totalFcfa)}',
      ),
    ),
  );

  List<Widget> _deliveryButtons() => [
    SizedBox(
      height: 52,
      child: FilledButton.icon(
        onPressed: _busy ? null : _savePdf,
        icon: const Icon(Icons.download),
        label: const Text('Enregistrer le PDF'),
      ),
    ),
    const SizedBox(height: 8),
    SizedBox(
      height: 52,
      child: OutlinedButton.icon(
        onPressed: _busy ? null : _sharePdf,
        icon: const Icon(Icons.share),
        label: const Text("Envoyer à l'imprimerie"),
      ),
    ),
    if (_pdfDelivered) ...[
      const SizedBox(height: 8),
      TextButton(
        onPressed: _busy ? null : _startNewOrder,
        child: const Text('Nouveau groupe'),
      ),
    ],
  ];
}
