import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/auth_service.dart';
import '../core/services/org_paths.dart';
import 'platform_screen.dart';
import 'register_screen.dart';

/// Après la connexion Firebase : trouve l'organisation du compte dans
/// `users/{uid}`, ouvre la session, puis affiche [child].
///
/// Un compte sans organisation voit l'écran d'invitation ; il passe seul au
/// menu dès que son arrivée est enregistrée.
class SessionGate extends StatefulWidget {
  final String uid;
  final WidgetBuilder child;

  const SessionGate({super.key, required this.uid, required this.child});

  @override
  State<SessionGate> createState() => _SessionGateState();
}

enum _GateState { loading, ready, join, platform, problem }

class _SessionGateState extends State<SessionGate> {
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;
  _GateState _state = _GateState.loading;
  String _problem = '';
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _listen() {
    _subscription?.cancel();
    _opening = false;
    // Métadonnées incluses : distingue « absent du cache » (hors ligne) de
    // « absent du serveur » (pas encore d'organisation).
    _subscription = RootPaths.account(widget.uid)
        .snapshots(includeMetadataChanges: true)
        .listen(
          _onAccount,
          onError: (_) => _show(_GateState.problem, 'Session invalide.'),
        );
  }

  void _show(_GateState state, [String problem = '']) {
    if (!mounted) return;
    setState(() {
      _state = state;
      _problem = problem;
    });
  }

  Future<void> _onAccount(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) async {
    if (_opening || _state == _GateState.ready) return;
    if (snapshot.exists) {
      final orgId = snapshot.data()?['orgId'];
      if (orgId is! String || orgId.isEmpty) {
        _show(
          _GateState.problem,
          "Ce compte vient d'une ancienne version et n'a pas encore été "
          'transféré.',
        );
        return;
      }
      _opening = true;
      try {
        await AuthService.instance.openSession(orgId);
        _show(_GateState.ready);
      } on SessionException catch (e) {
        _show(_GateState.problem, e.message);
      } catch (_) {
        _show(_GateState.problem, 'Session impossible à ouvrir.');
      }
      return;
    }
    if (snapshot.metadata.isFromCache) {
      _show(_GateState.problem, 'Connexion internet requise.');
      return;
    }
    try {
      final admin = await RootPaths.platformAdmin(
        widget.uid,
      ).get(const GetOptions(source: Source.server));
      // Arrivée enregistrée pendant cette lecture.
      if (_opening || _state == _GateState.ready) return;
      _show(admin.exists ? _GateState.platform : _GateState.join);
    } catch (_) {
      if (_opening || _state == _GateState.ready) return;
      _show(_GateState.problem, 'Connexion internet requise.');
    }
  }

  void _retry() {
    _show(_GateState.loading);
    _listen();
  }

  @override
  Widget build(BuildContext context) => switch (_state) {
    _GateState.loading => const Scaffold(
      body: Center(child: CircularProgressIndicator()),
    ),
    _GateState.ready => widget.child(context),
    _GateState.join => const RegisterScreen(signedIn: true),
    _GateState.platform => const PlatformScreen(),
    _GateState.problem => Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_problem, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _retry, child: const Text('Réessayer')),
              TextButton(
                onPressed: AuthService.instance.logout,
                child: const Text('Se déconnecter'),
              ),
            ],
          ),
        ),
      ),
    ),
  };
}
