// Menu principal et garde de route selon le rôle (profils fictifs injectés,
// sans Firebase).
//
// Ce fichier remplaçait un « smoke test » de CardManagerApp qui échouait déjà
// avant la mission : CardManagerApp exige une application Firebase initialisée
// ([core/no-app]) et le test attendait l'ancien menu unique (« Classer »,
// « Nettoyer les doublons », « Dupliquer une carte » visibles par tous), que
// le besoin remplace par un menu filtré par rôle.
import 'package:card_manager/core/services/auth_service.dart';
import 'package:card_manager/core/services/database_service.dart';
import 'package:card_manager/core/services/role_policy.dart';
import 'package:card_manager/screens/home_screen.dart';
import 'package:card_manager/screens/role_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

User _user(String role) => User(
  id: 'uid-test',
  username: 'compte_fictif',
  role: role,
  status: 'active',
  createdAt: DateTime(2026),
);

const _etudiant = "Classer carte d'étudiant";
const _visite = 'Classer carte de visite';
const _doublons = 'Nettoyer les doublons';
const _ocr = 'Scanner PDF de cartes';

Future<void> _pumpMenu(WidgetTester tester, String role) async {
  AuthService.instance.setCurrentUserForTest(_user(role));
  await tester.pumpWidget(const MaterialApp(home: MainMenuScreen()));
  await tester.pump();
}

void main() {
  tearDown(() => AuthService.instance.setCurrentUserForTest(null));

  testWidgets('admin : etudiant, visite et maintenance', (tester) async {
    await _pumpMenu(tester, 'admin');
    for (final label in [_etudiant, _visite, _doublons, _ocr]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.byTooltip('Administration'), findsOneWidget);
  });

  testWidgets('imprimerie : uniquement carte de visite', (tester) async {
    await _pumpMenu(tester, 'imprimerie');
    expect(find.text(_visite), findsOneWidget);
    for (final label in [_etudiant, _doublons, _ocr]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    expect(find.byTooltip('Administration'), findsNothing);
  });

  testWidgets('user : uniquement carte d\'etudiant', (tester) async {
    await _pumpMenu(tester, 'user');
    expect(find.text(_etudiant), findsOneWidget);
    expect(find.text(_ocr), findsOneWidget);
    for (final label in [_visite, _doublons]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    expect(find.byTooltip('Administration'), findsNothing);
  });

  testWidgets('role absent ou inconnu : aucune action, message clair', (
    tester,
  ) async {
    for (final role in ['', 'superadmin']) {
      await _pumpMenu(tester, role);
      expect(find.text(RolePolicy.noRoleMessage), findsOneWidget);
      for (final label in [_etudiant, _visite, _doublons, _ocr]) {
        expect(find.text(label), findsNothing, reason: '$role / $label');
      }
    }
  });

  testWidgets('le menu suit un changement de role en temps reel', (
    tester,
  ) async {
    await _pumpMenu(tester, 'user');
    expect(find.text(_etudiant), findsOneWidget);

    AuthService.instance.setCurrentUserForTest(_user('imprimerie'));
    // 1er pump : livraison asynchrone de l'événement (setState) ; 2e : rebuild.
    await tester.pump();
    await tester.pump();
    expect(find.text(_etudiant), findsNothing);
    expect(find.text(_visite), findsOneWidget);
  });

  testWidgets('RoleGuard ferme l\'acces quand le role est retire', (
    tester,
  ) async {
    AuthService.instance.setCurrentUserForTest(_user('admin'));
    await tester.pumpWidget(
      const MaterialApp(
        home: RoleGuard(
          action: AppAction.administration,
          child: Text('Ecran admin'),
        ),
      ),
    );
    expect(find.text('Ecran admin'), findsOneWidget);

    AuthService.instance.setCurrentUserForTest(_user('user'));
    await tester.pump();
    expect(find.text('Ecran admin'), findsNothing);
    expect(find.text('Acces refuse'), findsOneWidget);
  });
}
