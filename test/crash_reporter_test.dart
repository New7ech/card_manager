// Suivi des plantages : aucune donnée personnelle ne doit partir.
import 'dart:io';

import 'package:card_manager/core/services/crash_reporter.dart';
import 'package:card_manager/screens/crash_reports_screen.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 27, 12);
  final stack = StackTrace.fromString(
    '#0      Lot.confirm (package:card_manager/core/services/batch_service.dart:12:3)\n'
    '#1      main (file:///C:/Users/Awa%20Diallo/app/main.dart:4:1)\n'
    '#2      carte N00123456789 (dart:async/zone.dart:1399:13)\n',
  );

  test('ni message, ni numero de carte, ni nom de dossier', () {
    final report = CrashReport.from(
      StateError('Carte matricule_N00123456789 de Awa Diallo'),
      stack,
    );
    final sent = report.toMap(now)..remove('createdAt');
    expect(sent['type'], 'StateError');
    expect(
      sent['stack'],
      'package:card_manager/core/services/batch_service.dart:12:3\n'
      'dart:async/zone.dart:1399:13',
    );
    expect('$sent', isNot(contains('N00123456789')));
    expect('$sent', isNot(contains('Awa')));
  });

  test('code Firebase garde seulement s\'il est technique', () {
    CrashReport of(String code) => CrashReport.from(
      FirebaseException(plugin: 'cloud_firestore', code: code, message: 'N001'),
      null,
    );
    expect(of('permission-denied').code, 'permission-denied');
    expect(of('carte N001').code, '');
  });

  test('meme erreur, meme jour : meme document', () {
    CrashReport make(Object e) => CrashReport.from(e, stack);
    final id = make(StateError('a')).documentId('uid', now);
    expect(make(StateError('b')).documentId('uid', now), id);
    expect(id, matches(RegExp(r'^uid_20814_[0-9]$')));
    expect(
      make(StateError('a')).documentId('uid', now.add(const Duration(days: 1))),
      isNot(id),
    );
  });

  test('avant la connexion : garde puis envoie, sans jamais echouer', () async {
    final sent = <String>[];
    final reporter = CrashReporter.instance;
    final original = reporter.send;
    addTearDown(() {
      reporter.send = original;
      reporter.useAccount(null);
    });
    reporter.send = (uid, report) async {
      sent.add('$uid ${report.type}');
      throw StateError('hors ligne');
    };
    reporter.record(ArgumentError('x'), stack);
    expect(sent, isEmpty);
    reporter.useAccount('uid');
    reporter.record(StateError('y'), stack);
    await Future<void>.delayed(Duration.zero);
    expect(sent, ['uid ArgumentError', 'uid StateError']);
  });

  test('version egale a celle de pubspec.yaml', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('\nversion: $appVersion'),
    );
  });

  testWidgets('liste du super-admin', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CrashReportList(
            reports: [
              {
                'type': 'StateError',
                'code': '',
                'stack': 'package:card_manager/main.dart:1:1',
                'version': '1.0.0+1',
                'platform': 'android',
              },
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('StateError'));
    await tester.pumpAndSettle();
    expect(find.text('package:card_manager/main.dart:1:1'), findsOneWidget);
  });
}
