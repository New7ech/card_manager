import 'package:flutter/material.dart';

/// Mention de transparence sur le contrôle des impressions, accessible depuis
/// le menu (icône « Traçabilité ») et jamais affichée pendant le travail.
/// Texte aligné sur le paragraphe de politique interne.
const String traceabilityNotice =
    "L'application Card Manager enregistre, pour chaque impression de carte "
    "d'etudiant confirmee, l'identifiant de la carte (matricule, ou a defaut une empreinte du fichier image), la date, le "
    "compte de l'operateur et, en cas de reimpression, le motif saisi. Les "
    'duplications de cartes de visite (copies, motif, empreinte du fichier) et '
    'chaque sortie du PDF sont egalement tracees.\n\n'
    'Ces informations servent uniquement a prevenir les reimpressions non '
    'justifiees et a en rendre compte aux administrateurs. Elles ne peuvent '
    "pas etre modifiees par les operateurs. Un rapport recapitulatif, sans "
    "photo ni nom d'etudiant, est transmis aux administrateurs a chaque "
    'impression confirmee.\n\n'
    'Aucun membre de votre organisation, administrateurs compris, ne peut '
    "effacer ces journaux : ils sont supprimes automatiquement a la fin de la "
    'duree choisie par votre organisation (onglet « Donnees » du panneau '
    "admin). A la demande d'un etudiant, un administrateur peut effacer "
    "l'historique de sa carte, avec un motif trace.";

Future<void> showTraceabilityNotice(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Traçabilité des impressions'),
      content: const SingleChildScrollView(child: Text(traceabilityNotice)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Fermer'),
        ),
      ],
    ),
  );
}
