import 'dart:async';

import 'package:flutter/material.dart';

import '../core/services/auth_service.dart';
import '../core/services/role_policy.dart';

/// Garde de route : n'affiche [child] que si le rôle courant autorise [action].
/// Se réévalue en temps réel quand le rôle change (abonnement à
/// [AuthService.profileChanges]) ; sinon affiche un écran « Accès refusé ».
class RoleGuard extends StatefulWidget {
  final AppAction action;
  final Widget child;

  const RoleGuard({super.key, required this.action, required this.child});

  @override
  State<RoleGuard> createState() => _RoleGuardState();
}

class _RoleGuardState extends State<RoleGuard> {
  StreamSubscription? _subscription;

  @override
  void initState() {
    super.initState();
    _subscription = AuthService.instance.profileChanges.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final role = AuthService.instance.currentUser?.role;
    if (RolePolicy.can(role, widget.action)) return widget.child;

    return Scaffold(
      appBar: AppBar(title: const Text('Acces refuse')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline, size: 48, color: Colors.red.shade400),
              const SizedBox(height: 16),
              Text(
                AppRole.tryParse(role) == null
                    ? RolePolicy.noRoleMessage
                    : "Votre role ne permet pas d'acceder a cet ecran.",
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
