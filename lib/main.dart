import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart' as firebase_auth;
import 'core/services/app_environment.dart';
import 'core/services/auth_service.dart';
import 'core/services/crash_reporter.dart';
import 'core/services/firestore_cache.dart';
import 'core/services/org_paths.dart';
import 'core/services/private_pdfs.dart';
import 'core/services/role_policy.dart';
import 'core/services/telegram_service.dart';
import 'screens/login_screen.dart';
import 'screens/home_screen.dart';
import 'screens/session_gate.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Émulateur local par défaut : la production exige une option explicite.
  try {
    await AppEnvironment.current.initializeFirebase();
  } on EnvironmentException catch (e) {
    runApp(EnvironmentErrorApp(message: e.message));
    return;
  }

  await FirestoreCache.finishPendingClear();
  CrashReporter.instance.start(
    firebase_auth.FirebaseAuth.instance.authStateChanges().map((u) => u?.uid),
  );
  await PrivatePdfs.instance.sweep();

  // Le token Telegram ne doit plus jamais résider sur un appareil.
  await TelegramService.instance.purgeLegacyLocalConfig();

  runApp(const CardManagerApp());
}

// Clés globales : permettent au surveillant de session de fermer un écran
// devenu interdit et d'afficher un message, quel que soit l'écran ouvert.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> appMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// Rappel permanent de l'environnement, absent en production.
class EnvironmentBanner extends StatelessWidget {
  final String? label;
  final Widget child;

  const EnvironmentBanner({
    super.key,
    required this.label,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    if (label == null) return child;
    return Banner(
      message: label,
      location: BannerLocation.bottomStart,
      color: const Color(0xFF9A3412),
      child: child,
    );
  }
}

/// Écran affiché à la place de l'application si la configuration est invalide.
class EnvironmentErrorApp extends StatelessWidget {
  final String message;

  const EnvironmentErrorApp({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Configuration invalide\n\n$message',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}

class CardManagerApp extends StatelessWidget {
  const CardManagerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: appMessengerKey,
      title: 'Gestion de Cartes',
      debugShowCheckedModeBanner: false,
      builder: (_, child) => EnvironmentBanner(
        label: AppEnvironment.current.bannerLabel,
        child: child ?? const SizedBox.shrink(),
      ),
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E3A8A), // Sleek, premium deep blue
          primary: const Color(0xFF1E3A8A),
          secondary: const Color(0xFF10B981),
        ),
        useMaterial3: true,
      ),
      home: StreamBuilder<firebase_auth.User?>(
        stream: firebase_auth.FirebaseAuth.instance.authStateChanges(),
        builder: (_, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return _buildLoadingScreen();
          }

          if (snapshot.data == null) {
            return const LoginScreen();
          }

          final uid = snapshot.data!.uid;
          return SessionGate(
            key: ValueKey(uid),
            uid: uid,
            child: (_) =>
                _BlockWatcher(uid: uid, child: const MainMenuScreen()),
          );
        },
      ),
    );
  }

  Widget _buildLoadingScreen() {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}

class _BlockWatcher extends StatefulWidget {
  final String uid;
  final Widget child;

  const _BlockWatcher({required this.uid, required this.child});

  @override
  State<_BlockWatcher> createState() => _BlockWatcherState();
}

class _BlockWatcherState extends State<_BlockWatcher> {
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;
  bool _isHandlingAccountClosure = false;

  @override
  void initState() {
    super.initState();
    _startWatching();
  }

  @override
  void didUpdateWidget(covariant _BlockWatcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uid != widget.uid) {
      _subscription?.cancel();
      _isHandlingAccountClosure = false;
      _startWatching();
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _startWatching() {
    _subscription = OrgPaths.current.members
        .doc(widget.uid)
        .snapshots()
        .listen(_handleProfileSnapshot, onError: _handleWatchError);
  }

  // Un refus d'accès sur son propre profil signifie une session invalide :
  // on déconnecte plutôt que de laisser l'app tourner avec un rôle périmé.
  Future<void> _handleWatchError(Object error) async {
    if (_isHandlingAccountClosure) return;
    // Déconnexion volontaire : l'écoute est refusée juste après, sans anomalie.
    if (AuthService.instance.currentUser == null) return;
    _isHandlingAccountClosure = true;
    await _closeSession('Session invalide. Veuillez vous reconnecter.');
  }

  Future<void> _handleProfileSnapshot(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) async {
    if (_isHandlingAccountClosure || AuthService.instance.isDeletingAccount) {
      return;
    }

    final status = snapshot.data()?['status']?.toString();
    if (snapshot.exists && status == 'active') {
      _applyProfile(snapshot.data()!);
      return;
    }

    _isHandlingAccountClosure = true;
    await _closeSession(_accountClosureMessage(snapshot, status));
  }

  // Ferme aussi les écrans ouverts au-dessus du menu.
  Future<void> _closeSession(String message) async {
    LoginScreenNotice.showOnNextBuild(message);
    appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    await AuthService.instance.logout();
  }

  // Répercute en temps réel un changement de rôle : retour au menu principal
  // (qui se reconstruit selon le nouveau rôle) et message explicite.
  void _applyProfile(Map<String, dynamic> data) {
    final result = AuthService.instance.applyProfileSnapshot(widget.uid, data);
    if (!result.roleChanged) return;

    appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    final newRole = AppRole.tryParse(AuthService.instance.currentUser?.role);
    appMessengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text(
          newRole == null
              ? 'Votre role a ete retire par un administrateur.'
              : 'Votre role a ete modifie : ${newRole.label}.',
        ),
      ),
    );
  }

  String _accountClosureMessage(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
    String? status,
  ) {
    if (!snapshot.exists || status == 'deleted') {
      return 'Compte supprime par un administrateur.';
    }
    if (status == 'blocked') {
      return 'Compte bloque par un administrateur.';
    }
    return 'Compte desactive par un administrateur.';
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
