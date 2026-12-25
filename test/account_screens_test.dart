// Connexion et arrivée par invitation : champs demandés (sans Firebase).
import 'package:card_manager/screens/login_screen.dart';
import 'package:card_manager/screens/register_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder _field(String label) => find.widgetWithText(TextFormField, label);

void main() {
  testWidgets('connexion : organisation demandee sauf avec un email', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    expect(_field('Organisation'), findsOneWidget);
    await tester.enterText(
      _field("Nom d'utilisateur ou email"),
      'a@exemple.test',
    );
    await tester.pump();
    expect(_field('Organisation'), findsNothing);
    expect(find.text('Créer un compte'), findsNothing);
    expect(find.text("J'ai une invitation"), findsOneWidget);
  });

  testWidgets('nouveau compte : code invalide refuse avant tout envoi', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 3000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: RegisterScreen()));
    expect(_field('Mot de passe'), findsOneWidget);
    await tester.enterText(_field("Code d'invitation"), 'org-a/COURT');
    await tester.tap(find.text('Rejoindre'));
    await tester.pump();
    expect(find.textContaining('Exemple : organisation/'), findsOneWidget);
  });

  testWidgets('compte deja connecte : ni email ni mot de passe', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: RegisterScreen(signedIn: true)),
    );
    expect(_field("Code d'invitation"), findsOneWidget);
    expect(_field('Mot de passe'), findsNothing);
    expect(_field('Email (recommandé)'), findsNothing);
    expect(find.text('Se déconnecter'), findsOneWidget);
  });
}
