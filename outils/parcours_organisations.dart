// Parcours complet sur l'ÉMULATEUR, avec les vrais services de l'application :
// organisation, admin, opérateur, lot, confirmation, blocage.
//   node outils/comptes_fictifs.mjs
//   flutter run -d chrome -t outils/parcours_organisations.dart
// Chaque lancement crée une organisation fictive différente.
import 'dart:convert';

import 'package:card_manager/core/services/admin_actions.dart';
import 'package:card_manager/core/services/app_environment.dart';
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/batch_service.dart';
import 'package:card_manager/core/services/batch_state.dart';
import 'package:card_manager/core/services/org_paths.dart';
import 'package:card_manager/core/services/organisation_export.dart';
import 'package:card_manager/core/services/organisation_service.dart';
import 'package:card_manager/core/services/print_history_service.dart';
import 'package:card_manager/core/services/retention.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:card_manager/core/services/student_batch.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:flutter/material.dart';

const _password = 'Fictif-123456';
final _lines = ValueNotifier<List<String>>([]);
final _auth = AuthService.instance;

void _log(String line) {
  debugPrint('PARCOURS $line');
  _lines.value = [..._lines.value, line];
}

Future<void> _step(String name, Future<bool> Function() check) async {
  bool ok;
  var detail = '';
  try {
    ok = await check();
  } catch (e) {
    ok = false;
    detail = ' ($e)';
  }
  _log('${ok ? 'OK' : 'ECHEC'} $name$detail');
}

Future<void> _login(String identifier, String orgId, String password) async {
  final result = await _auth.login(
    identifier: identifier,
    orgId: orgId,
    password: password,
  );
  if (!result.success) throw StateError(result.message);
}

Future<bool> _denied(Future<Object?> Function() action) async {
  try {
    await action();
    return false;
  } on FirebaseException catch (e) {
    return e.code == 'permission-denied';
  }
}

Future<StudentBatchDraft> _draft(List<String> values, {String? reason}) async {
  final draft = StudentBatchDraft(sourcePaths: values);
  for (var i = 0; i < values.length; i++) {
    draft.setIdentifier(i, values[i]);
  }
  draft.applyHistory(
    await PrintHistoryService.instance.fetch(draft.keysToCheck),
    DateTime.now(),
  );
  for (var i = 0; i < values.length; i++) {
    if (reason != null &&
        draft.cards[i].historyStatus == HistoryStatus.dejaImprimee) {
      draft.decide(i, CardDecision.reimprimer, reason: reason);
    }
  }
  return draft;
}

/// Vrai si l'action est refusée avec un message contenant [text].
Future<bool> _refused(Future<void> Function() action, String text) async {
  try {
    await action();
    return false;
  } on BatchException catch (e) {
    return e.message.contains(text);
  }
}

Future<String> _print(StudentBatchDraft draft) async {
  final id = await BatchService.instance.submit(draft);
  await _finish(id);
  return id;
}

Future<void> _export(String id) async {
  final service = BatchService.instance;
  await service.transition(
    id,
    BatchStatus.controle,
    BatchStatus.pdfPrepare,
    pdfSha256: 'a' * 64,
  );
  await service.recordExport(id, channel: 'partage');
}

Future<void> _finish(String id) async {
  final service = BatchService.instance;
  await _export(id);
  await service.transition(
    id,
    BatchStatus.pdfPrepare,
    BatchStatus.envoyeImprimerie,
  );
  final result = await service.confirm(id, BatchStatus.envoyeImprimerie);
  if (!result.ok) throw StateError('conflits ${result.conflicts}');
}

Future<void> _run() async {
  final suffix = DateTime.now().millisecondsSinceEpoch;
  final orgId = 'parcours-$suffix';
  final adminEmail = 'admin-$suffix@exemple.test';
  late String adminCode;
  late String operatorCode;
  late String operatorUid;
  late String batchId;
  late String cancelledId;
  late String reprintId;
  final studentImage = 'AB' * 16;

  await _step('super-admin : cree une organisation', () async {
    await _login('super-admin@exemple.test', '', 'fictif-123456');
    adminCode = (await OrganisationService.instance.create(
      orgId: orgId,
      name: 'Parcours fictif',
    )).toString();
    return true;
  });
  await _step('super-admin : aucun acces aux lots ni aux membres', () async {
    final org = OrgPaths(orgId);
    return await _denied(() => org.batches.get()) &&
        await _denied(() => org.members.get());
  });
  await _auth.logout();

  await _step('code inconnu refuse, compte retire', () async {
    final r = await _auth.joinWithNewAccount(
      invitation: '$orgId/ZZZZ-ZZZZ-9999',
      username: 'chef',
      password: _password,
    );
    return !r.success &&
        r.message.contains('inconnu') &&
        FirebaseAuth.instance.currentUser == null;
  });
  await _step('admin : arrive avec son code et un email', () async {
    final r = await _auth.joinWithNewAccount(
      invitation: adminCode,
      username: 'Chef',
      password: _password,
      email: adminEmail,
    );
    if (!r.success) throw StateError(r.message);
    final user = await _auth.openSession(orgId);
    return user.role == 'admin' && user.username == 'chef';
  });
  await _step('admin : invite un operateur', () async {
    operatorCode = (await OrganisationService.instance.invite(
      AppRole.user,
    )).toString();
    return true;
  });
  await _auth.logout();

  await _step('code deja utilise refuse', () async {
    final r = await _auth.joinWithNewAccount(
      invitation: adminCode,
      username: 'autre',
      password: _password,
    );
    return !r.success && r.message.contains('deja ete utilisee');
  });
  await _step('nom deja pris refuse', () async {
    final r = await _auth.joinWithNewAccount(
      invitation: operatorCode,
      username: 'chef',
      password: _password,
    );
    return !r.success && r.message.contains('deja pris');
  });
  await _step('operateur : arrive sans email', () async {
    final r = await _auth.joinWithNewAccount(
      invitation: operatorCode,
      username: 'operateur',
      password: _password,
    );
    if (!r.success) throw StateError(r.message);
    final user = await _auth.openSession(orgId);
    operatorUid = user.id;
    return user.role == 'user' && _auth.accountEmail == null;
  });
  await _step('operateur : lot de 8 cartes confirme', () async {
    final draft = await _draft([for (var i = 1; i <= 8; i++) 'ETU-000$i']);
    batchId = await _print(draft..setFingerprint(0, 'ab' * 32));
    return true;
  });
  await _step('operateur : rapport final publie une seule fois', () async {
    final first = await BatchService.instance.sendReport(batchId);
    final second = await BatchService.instance.sendReport(batchId);
    return first == 'Rapport envoye.' && second == 'Rapport deja envoye.';
  });
  await _step('operateur : reimpression sans motif bloquee', () async {
    return !(await _draft(['ETU-0001'])).canProceed;
  });
  await _step('operateur : reimpression avec motif confirmee', () async {
    await _print(await _draft(['ETU-0001'], reason: 'Carte perdue'));
    return true;
  });
  await _step('operateur : PDF sorti puis annule, motif exige', () async {
    final service = BatchService.instance;
    final id = await service.submit(await _draft(['ETU-0100']));
    cancelledId = id;
    await _export(id);
    Future<void> cancel(String reason) => service.transition(
      id,
      BatchStatus.pdfPrepare,
      BatchStatus.annule,
      reason: reason,
    );
    final refused = await _refused(() => cancel(''), 'motif');
    await cancel('Planche ratee');
    return refused;
  });
  await _step('operateur : autre organisation refusee', () async {
    final other = OrgPaths('imprimerie-fictive');
    return await _denied(() => other.batches.get()) &&
        await _denied(() => other.organisation.get());
  });
  await _auth.logout();

  await _step('admin : se reconnecte avec son email', () async {
    await _login(adminEmail, '', _password);
    return (await _auth.openSession(orgId)).role == 'admin';
  });
  await _step(
    'admin : voit lots, rapports, flux et sortie non confirmee',
    () async {
      final org = OrgPaths.current;
      final batches = await org.batches
          .where('status', isEqualTo: 'impression_confirmee')
          .get();
      final reports = await org.reports.get();
      final feed = await org.activityFeed.get();
      final open = await org.batches.where('toReview', isEqualTo: true).get();
      return batches.size == 2 &&
          reports.size == 3 &&
          feed.size == 2 &&
          open.docs.map((d) => d.id).join() == cancelledId;
    },
  );
  await _step('admin : verifie la sortie, n\'efface aucun journal', () async {
    final org = OrgPaths.current;
    await AdminActions.reviewExport(cancelledId, 'Planche detruite');
    final open = await org.batches.where('toReview', isEqualTo: true).get();
    final event = (await org.exportEvents.limit(1).get()).docs.single;
    return open.size == 0 && await _denied(() => event.reference.delete());
  });
  await _step('carte de visite : image d\'etudiant refusee', () async {
    Future<void> duplicate(String fingerprint, {bool read = false}) =>
        BatchService.instance.recordDuplication(
          copies: 30,
          fingerprint: fingerprint,
          reason: 'Commande fictive',
          studentCardRead: read,
        );
    final known = await _refused(() => duplicate(studentImage), "d'etudiant");
    final read = await _refused(
      () => duplicate('CD' * 16, read: true),
      "d'etudiant",
    );
    await duplicate('CD' * 16);
    return known && read;
  });
  await _step('admin : exige l\'approbation des reimpressions', () async {
    await AdminActions.setReprintApproval(true);
    return true;
  });
  await _auth.logout();

  await _step('operateur : reimpression en attente, PDF refuse', () async {
    await _login('operateur', orgId, _password);
    await _auth.openSession(orgId);
    final service = BatchService.instance;
    reprintId = await service.submit(
      await _draft(['ETU-0002'], reason: 'Carte abimee'),
    );
    final approval = await service.fetchApproval(reprintId);
    return approval.pending.length == 1 &&
        await _refused(() => _export(reprintId), 'regles de securite');
  });
  await _auth.logout();

  await _step('admin : refuse puis approuve la reimpression', () async {
    await _login(adminEmail, '', _password);
    await _auth.openSession(orgId);
    final key = (await _draft(['ETU-0002'])).keysToCheck.first;
    Future<void> decide(String reason, {String? refusal}) =>
        AdminActions.decideReprint(
          batchId: reprintId,
          cardKey: key,
          cardLabel: 'ETU-0002',
          askedReason: reason,
          refusal: refusal,
        );
    var stale = false;
    try {
      await decide('Motif perime');
    } on AdminActionException catch (e) {
      stale = e.message.contains('a change');
    }
    await decide('Carte abimee', refusal: 'Deja remise');
    final approval = await BatchService.instance.fetchApproval(reprintId);
    await decide('Carte abimee');
    return stale && approval.refused[key] == 'Deja remise';
  });
  await _auth.logout();

  await _step('operateur : reimpression approuvee confirmee', () async {
    await _login('operateur', orgId, _password);
    await _auth.openSession(orgId);
    await _finish(reprintId);
    return true;
  });
  await _auth.logout();

  await _step('admin : remet a zero des compteurs, avec trace', () async {
    await _login(adminEmail, '', _password);
    await _auth.openSession(orgId);
    await AdminActions.resetStats(operatorUid, 'operateur');
    final logs = await OrgPaths.current.activityFeed
        .where('action', isEqualTo: 'Reinitialisation Stats')
        .get();
    return logs.docs.single.data()['refId'] == operatorUid;
  });
  await _step(
    'admin : regle les durees, appliquees au journal suivant',
    () async {
      final org = OrgPaths.current;
      await AdminActions.setRetention(
        const RetentionPeriods(journalDays: 180, cardDays: 730),
      );
      await AdminActions.logExport();
      final log =
          (await org.activityFeed
                  .where('action', isEqualTo: 'Export Donnees')
                  .get())
              .docs
              .single;
      final end = (log.data()['expireAt'] as Timestamp).toDate();
      return end.difference(DateTime.now()).inDays >= 179;
    },
  );
  await _step('admin : exporte toute l\'organisation', () async {
    final bytes = await OrganisationExport.run();
    final data = json.decode(utf8.decode(bytes)) as Map<String, dynamic>;
    final invitations = data['invitations'] as List;
    return (data['cards'] as List).length == 8 &&
        (data['members'] as List).length == 2 &&
        (data['student_images'] as List).length == 1 &&
        (data['print_events'] as List).length == 10 &&
        invitations.every((i) => '${i['id']}'.endsWith('********')) &&
        (data['cards'] as List).every((c) => c['expireAt'] is String);
  });
  await _step(
    'admin : efface l\'historique d\'une carte, avec trace',
    () async {
      final org = OrgPaths.current;
      const cardKey = 'matricule_ETU-0003';
      await AdminActions.eraseCard(cardKey, 'Demande ecrite');
      final hash = sha256.convert(utf8.encode(cardKey)).toString();
      final log = await org.activityFeed.where('refId', isEqualTo: hash).get();
      final draft = await _draft(['ETU-0003']);
      return !(await org.cards.doc(cardKey).get()).exists &&
          !'${log.docs.single.data()}'.contains('ETU-0003') &&
          draft.canProceed;
    },
  );
  await _step('admin : ne peut pas supprimer son propre compte', () async {
    return !(await _auth.deleteMyAccount(_password)).success;
  });
  late String leaverCode;
  await _step('admin : invite une personne qui partira', () async {
    leaverCode = (await OrganisationService.instance.invite(
      AppRole.user,
    )).toString();
    return true;
  });
  await _auth.logout();
  await _step(
    'membre : arrive avec un email puis supprime son compte',
    () async {
      final email = 'depart-$suffix@exemple.test';
      final r = await _auth.joinWithNewAccount(
        invitation: leaverCode,
        username: 'depart',
        password: _password,
        email: email,
      );
      if (!r.success) throw StateError(r.message);
      await _auth.openSession(orgId);
      final wrong = await _auth.deleteMyAccount('Mauvais-1');
      final right = await _auth.deleteMyAccount(_password);
      final again = await _auth.login(
        identifier: email,
        orgId: '',
        password: _password,
      );
      return !wrong.success &&
          right.message == 'Compte supprime.' &&
          !again.success &&
          FirebaseAuth.instance.currentUser == null;
    },
  );
  await _step('admin : fiche du depart sans email, avec date de fin', () async {
    await _login(adminEmail, '', _password);
    await _auth.openSession(orgId);
    final member =
        (await OrgPaths.current.members
                .where('username', isEqualTo: 'depart')
                .get())
            .docs
            .single
            .data();
    return member['status'] == 'deleted' &&
        !member.containsKey('email') &&
        member['expireAt'] is Timestamp;
  });
  await _step('admin : change le role puis bloque l\'operateur', () async {
    final r = await _auth.changeUserRole(
      targetUid: operatorUid,
      currentTargetRole: 'user',
      newRole: 'imprimerie',
      activeAdminCount: 1,
    );
    final untraced = await _denied(
      () => OrgPaths.current.members.doc(operatorUid).update({
        'status': 'blocked',
      }),
    );
    await AdminActions.setMemberStatus(operatorUid, 'operateur', 'blocked');
    return r.success && untraced;
  });
  await _step('admin : change son mot de passe', () async {
    final wrong = await _auth.changePassword('Mauvais-1', 'Nouveau-1234');
    final right = await _auth.changePassword(_password, 'Nouveau-1234');
    return !wrong.success && right.success;
  });
  await _step('admin : demande un lien de reinitialisation', () async {
    return (await _auth.sendPasswordReset(adminEmail)).success;
  });
  await _auth.logout();

  await _step('operateur bloque : fiche lisible, aucune action', () async {
    await _login('operateur', orgId, _password);
    final user = await _auth.openSession(orgId);
    return user.status == 'blocked' &&
        await _denied(() => OrgPaths.current.cards.doc('x').get());
  });
  await _auth.logout();
  _log('FIN');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (AppEnvironment.current.kind != EnvironmentKind.emulateur) {
    throw StateError('Parcours réservé à l\'émulateur.');
  }
  await AppEnvironment.current.initializeFirebase();
  runApp(
    MaterialApp(
      home: Scaffold(
        body: ValueListenableBuilder(
          valueListenable: _lines,
          builder: (_, lines, _) =>
              ListView(children: [for (final l in lines) Text(l)]),
        ),
      ),
    ),
  );
  await _run();
}
