import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/services/file_service.dart';
import '../core/services/group_print_order.dart';
import '../core/services/hash_service.dart';
import '../core/services/payment_gateway.dart';
import '../core/services/pdf_service.dart';
import '../core/services/private_pdfs.dart';

/// Impression groupée des étudiants, sans compte : le responsable du groupe
/// rassemble les cartes de ses camarades, paie 125 FCFA par carte, puis
/// enregistre ou partage la planche PDF pour l'imprimerie.
///
/// Le PDF n'est produit qu'après le paiement ([GroupPrintOrder.canDeliverPdf]).
class GroupPrintScreen extends StatefulWidget {
  const GroupPrintScreen({super.key, this.gateway, this.pickFiles});

  /// Moyen de paiement ; par défaut le paiement de test (aucun débit).
  final PaymentGateway? gateway;

  /// Sélection des fichiers (injectable pour les tests).
  final Future<List<XFile>?> Function()? pickFiles;

  @override
  State<GroupPrintScreen> createState() => _GroupPrintScreenState();
}

class _GroupPrintScreenState extends State<GroupPrintScreen> {
  late final PaymentGateway _gateway = widget.gateway ?? TestPaymentGateway();
  late GroupPrintOrder _order = _newOrder();

  bool _busy = false;
  String? _busyLabel;
  Uint8List? _pdfBytes;
  bool _pdfDelivered = false;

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
        _showSnackBar('Paiement reçu. Vous pouvez enregistrer le PDF.');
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

  Future<Uint8List> _paidPdf() async {
    if (!_order.canDeliverPdf) {
      throw StateError('Le PDF est délivré après le paiement.');
    }
    return _pdfBytes ??= await PdfService.generateCardGridPdf(
      _order.cards.map((c) => c.file).toList(),
      traceInfo: _order.traceInfo(),
    );
  }

  Future<void> _savePdf() async {
    if (!_order.canDeliverPdf) return;
    String? target;
    await _run('Préparation du PDF...', () async {
      final bytes = await _paidPdf();
      if (kIsWeb) {
        await XFile.fromData(
          bytes,
          name: _fileName,
          mimeType: 'application/pdf',
        ).saveTo(_fileName);
        target = 'Téléchargements/$_fileName';
        return;
      }
      target = await FilePicker.platform.saveFile(
        dialogTitle: 'Enregistrer le PDF du groupe',
        fileName: _fileName,
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        bytes: bytes,
      );
      // Sur ordinateur, la fenêtre ne fait que choisir l'emplacement.
      if (target != null && !(Platform.isAndroid || Platform.isIOS)) {
        await File(target!).writeAsBytes(bytes);
      }
    });
    if (target != null && mounted) {
      setState(() => _pdfDelivered = true);
      _showSnackBar('PDF enregistré : $target');
    }
  }

  Future<void> _sharePdf() async {
    if (!_order.canDeliverPdf) return;
    XFile? pdf;
    await _run('Préparation du PDF...', () async {
      final bytes = await _paidPdf();
      if (kIsWeb) {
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
    try {
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [pdf!],
          text: 'Impression groupée ${_order.reference}',
        ),
      );
      if (!mounted) return;
      if (result.status == ShareResultStatus.success) {
        setState(() => _pdfDelivered = true);
      } else if (result.status == ShareResultStatus.unavailable) {
        _showShareUnavailable();
      }
    } catch (_) {
      _showShareUnavailable();
    }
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
    });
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

  /// Quitter fait perdre la liste, et après paiement le droit au PDF.
  bool get _leavingLosesWork =>
      _order.cardCount > 0 && !(_order.isPaid && _pdfDelivered);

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
