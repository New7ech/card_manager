import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'admin_actions.dart';
import 'org_paths.dart';

/// Toutes les données d'une organisation dans un fichier JSON lisible par
/// d'autres outils. Réservé aux admins, et tracé AVANT la lecture.
class OrganisationExport {
  OrganisationExport._();

  static const _pageSize = 500;

  static Future<Uint8List> run({
    void Function(String collection, int count)? onProgress,
  }) async {
    final org = OrgPaths.current;
    await AdminActions.logExport();
    const server = GetOptions(source: Source.server);
    final data = <String, Object?>{
      'format': 'card_manager/1',
      'exporteLe': DateTime.now().toUtc().toIso8601String(),
      'organisation': {
        'id': org.orgId,
        ...?(await org.organisation.get(server)).data(),
      },
    };
    final collections = {
      'members': org.members,
      'invitations': org.invitations,
      'batches': org.batches,
      'cards': org.cards,
      'print_events': org.printEvents,
      'export_events': org.exportEvents,
      'student_images': org.studentImages,
      'duplication_events': org.duplicationEvents,
      'reports': org.reports,
      'activity_feed': org.activityFeed,
      'usage': org.usage,
      'offer_events': org.offerEvents,
    };
    for (final MapEntry(key: name, value: collection) in collections.entries) {
      final documents = <Map<String, dynamic>>[];
      QueryDocumentSnapshot<Map<String, dynamic>>? last;
      while (true) {
        var query = collection.orderBy(FieldPath.documentId).limit(_pageSize);
        if (last != null) query = query.startAfterDocument(last);
        final page = await query.get(server);
        for (final doc in page.docs) {
          // Un code d'invitation encore valable ouvre l'organisation.
          final id = name == 'invitations'
              ? '${doc.id.substring(0, 4)}********'
              : doc.id;
          documents.add({...doc.data(), 'id': id});
        }
        onProgress?.call(name, documents.length);
        if (page.docs.length < _pageSize) break;
        last = page.docs.last;
      }
      data[name] = documents;
    }
    return encode(data);
  }

  static Uint8List encode(Map<String, Object?> data) => utf8.encode(
    JsonEncoder.withIndent(
      '  ',
      (value) => value is Timestamp
          ? value.toDate().toUtc().toIso8601String()
          : value.toString(),
    ).convert(data),
  );
}
