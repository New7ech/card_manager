import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../core/services/account_identity.dart';
import '../core/services/organisation_service.dart';

/// Affiche un code d'invitation à copier ou à partager.
Future<void> showInvitationDialog(BuildContext context, InviteCode invite) {
  final message =
      'Gestion de Cartes : rejoignez « ${invite.orgId} ». Dans '
      "l'application, choisissez « J'ai une invitation » et saisissez ce code, "
      'valable ${OrganisationService.inviteDays} jours et une seule fois : '
      '$invite';
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text("Code d'invitation"),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            '$invite',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          const Text(
            'Valable ${OrganisationService.inviteDays} jours, une seule fois. '
            'Envoyez-le seulement à la personne concernée.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Fermer'),
        ),
        TextButton(
          onPressed: () => Clipboard.setData(ClipboardData(text: '$invite')),
          child: const Text('Copier'),
        ),
        FilledButton(
          onPressed: () => SharePlus.instance.share(ShareParams(text: message)),
          child: const Text('Partager'),
        ),
      ],
    ),
  );
}
