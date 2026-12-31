import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'local_data_directory.dart';

/// Reçu d'une impression groupée payée, gardé sur le téléphone avec son PDF :
/// un groupe qui quitte l'écran après avoir payé retrouve son PDF en revenant.
class GroupPrintReceipt {
  const GroupPrintReceipt({
    required this.reference,
    required this.cardCount,
    required this.amountFcfa,
    required this.transactionId,
    required this.testMode,
    required this.paidAt,
    required this.pdfPath,
  });

  final String reference;
  final int cardCount;
  final int amountFcfa;
  final String transactionId;
  final bool testMode;
  final DateTime paidAt;

  /// Chemin du PDF dans le dossier privé de l'application.
  final String pdfPath;

  String get fileName => 'impression_groupee_$reference.pdf';

  Map<String, dynamic> toJson() => {
    'reference': reference,
    'cardCount': cardCount,
    'amountFcfa': amountFcfa,
    'transactionId': transactionId,
    'testMode': testMode,
    'paidAt': paidAt.toIso8601String(),
    'pdfPath': pdfPath,
  };

  static GroupPrintReceipt fromJson(Map<String, dynamic> json) =>
      GroupPrintReceipt(
        reference: json['reference'] as String,
        cardCount: json['cardCount'] as int,
        amountFcfa: json['amountFcfa'] as int,
        transactionId: json['transactionId'] as String,
        testMode: json['testMode'] as bool,
        paidAt: DateTime.parse(json['paidAt'] as String),
        pdfPath: json['pdfPath'] as String,
      );
}

/// Reçus et PDF payés, dans `impression_groupee/` du dossier privé de
/// l'application (hors du dossier `pdf/` nettoyé par `PrivatePdfs.sweep`).
///
/// Les PDF contiennent des photos de cartes d'étudiants : ils sont effacés
/// quand le groupe les retire, et au plus tard après [keepFor].
/// Version web : aucun fichier local, rien n'est gardé.
class GroupPrintReceiptStore {
  static final GroupPrintReceiptStore instance = GroupPrintReceiptStore(
    localDataDirectory,
  );

  /// [_directory] : dossier privé (injectable pour les tests).
  GroupPrintReceiptStore(this._directory, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final Future<Directory> Function() _directory;
  final DateTime Function() _clock;

  /// Durée maximale de conservation d'un PDF payé sur le téléphone.
  static const keepFor = Duration(days: 30);

  /// Vrai si les reçus survivent à la fermeture de l'écran.
  bool get isAvailable => !kIsWeb;

  Future<Directory> _folder() async => Directory(
    '${(await _directory()).path}/impression_groupee',
  ).create(recursive: true);

  /// Écrit le PDF puis le reçu (le reçu en dernier : sans lui, le PDF est
  /// ignoré et effacé au prochain [list]).
  Future<GroupPrintReceipt?> save({
    required String reference,
    required int cardCount,
    required int amountFcfa,
    required String transactionId,
    required bool testMode,
    required List<int> pdfBytes,
  }) async {
    if (!isAvailable) return null;
    final folder = await _folder();
    final pdf = await File(
      '${folder.path}/$reference.pdf',
    ).writeAsBytes(pdfBytes, flush: true);
    final receipt = GroupPrintReceipt(
      reference: reference,
      cardCount: cardCount,
      amountFcfa: amountFcfa,
      transactionId: transactionId,
      testMode: testMode,
      paidAt: _clock(),
      pdfPath: pdf.path,
    );
    await File(
      '${folder.path}/$reference.json',
    ).writeAsString(json.encode(receipt.toJson()), flush: true);
    return receipt;
  }

  /// Reçus gardés, du plus récent au plus ancien. Efface au passage les reçus
  /// trop anciens, ceux dont le PDF a disparu et les PDF sans reçu.
  Future<List<GroupPrintReceipt>> list() async {
    if (!isAvailable) return const [];
    final folder = await _folder();
    final receipts = <GroupPrintReceipt>[];
    final keptPdfs = <String>{};
    final oldest = _clock().subtract(keepFor);
    await for (final f in folder.list()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      try {
        final receipt = GroupPrintReceipt.fromJson(
          Map<String, dynamic>.from(json.decode(await f.readAsString()) as Map),
        );
        final pdf = File(receipt.pdfPath);
        if (receipt.paidAt.isBefore(oldest) || !await pdf.exists()) {
          await _deleteQuietly(pdf);
          await _deleteQuietly(f);
          continue;
        }
        keptPdfs.add(pdf.path);
        receipts.add(receipt);
      } catch (e) {
        // Reçu illisible : dans le doute, rien n'est effacé.
        debugPrint('Reçu illisible ${f.path} : $e');
      }
    }
    await for (final f in folder.list()) {
      if (f is File && f.path.endsWith('.pdf') && !keptPdfs.contains(f.path)) {
        final receiptFile = File(f.path.replaceFirst(RegExp(r'\.pdf$'), '.json'));
        if (!await receiptFile.exists()) await _deleteQuietly(f);
      }
    }
    receipts.sort((a, b) => b.paidAt.compareTo(a.paidAt));
    return receipts;
  }

  Future<List<int>> readPdf(GroupPrintReceipt receipt) =>
      File(receipt.pdfPath).readAsBytes();

  /// Le groupe retire le PDF du téléphone (déjà imprimé, par exemple).
  Future<void> delete(GroupPrintReceipt receipt) async {
    if (!isAvailable) return;
    final folder = await _folder();
    await _deleteQuietly(File(receipt.pdfPath));
    await _deleteQuietly(File('${folder.path}/${receipt.reference}.json'));
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Fichier ouvert ailleurs : rattrapé au prochain passage.
    }
  }
}
