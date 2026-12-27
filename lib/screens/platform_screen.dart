import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../core/services/account_identity.dart';
import '../core/services/auth_service.dart';
import '../core/services/offer.dart';
import '../core/services/org_paths.dart';
import '../core/services/organisation_service.dart';
import 'crash_reports_screen.dart';
import 'invitation_dialog.dart';
import 'offer_dialog.dart';

/// Espace du super-admin : créer une organisation, inviter son admin, régler
/// son offre et la suspendre. Il ne donne accès à aucune carte, aucun lot ni
/// aucun membre (règles Firestore).
class PlatformScreen extends StatefulWidget {
  const PlatformScreen({super.key});

  @override
  State<PlatformScreen> createState() => _PlatformScreenState();
}

class _PlatformScreenState extends State<PlatformScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _id = TextEditingController();
  OfferPlan _plan = OfferPlan.decouverte;
  int _limit = ReadLimits.page;
  late var _stream = _load();
  bool _busy = false;

  Stream<QuerySnapshot<Map<String, dynamic>>> _load() =>
      RootPaths.organisations.orderBy('name').limit(_limit).snapshots();

  @override
  void dispose() {
    _name.dispose();
    _id.dispose();
    super.dispose();
  }

  Future<void> _run(Future<InviteCode?> Function() action) async {
    setState(() => _busy = true);
    try {
      final invite = await action();
      if (mounted && invite != null)
        await showInvitationDialog(context, invite);
    } on OrganisationException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: Colors.red.shade800,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (!_formKey.currentState!.validate()) return;
    await _run(() async {
      final invite = await OrganisationService.instance.create(
        orgId: _id.text.trim(),
        name: _name.text,
        plan: _plan,
      );
      _name.clear();
      _id.clear();
      return invite;
    });
  }

  Future<void> _editOffer(String orgId, Map<String, dynamic> data) =>
      _run(() async {
        final service = OrganisationService.instance;
        final offer = Offer.fromOrganisation(data);
        int? used;
        if (offer != null) {
          try {
            used = await service.usedCards(orgId, offer);
          } catch (_) {
            // Affiché dans la fenêtre : le réglage reste possible.
          }
        }
        if (!mounted) return null;
        final changed = await showDialog<Offer>(
          context: context,
          builder: (_) => OfferDialog(
            name: '${data['name'] ?? orgId}',
            offer: offer,
            used: used,
          ),
        );
        if (changed == null) return null;
        await service.setOffer(orgId, changed);
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(content: Text('Offre enregistrée.')));
        }
        return null;
      });

  String _summary(String orgId, Offer? offer) => offer == null
      ? '$orgId · aucune offre'
      : '$orgId · ${offer.plan.label} · ${offer.quotaCards} cartes'
            '${offer.monthly ? ' par mois' : ''} · '
            "jusqu'au ${OfferStatus.formatDate(offer.endsAt)}"
            '${offer.suspended ? ' · SUSPENDUE' : ''}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Organisations'),
        actions: [
          IconButton(
            tooltip: 'Plantages',
            icon: const Icon(Icons.bug_report_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const CrashReportsScreen(),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Déconnexion',
            icon: const Icon(Icons.logout),
            onPressed: AuthService.instance.logout,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _name,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: "Nom de l'organisation",
                  ),
                  validator: (v) =>
                      v!.trim().isEmpty ? 'Saisissez un nom' : null,
                ),
                TextFormField(
                  controller: _id,
                  maxLength: 30,
                  decoration: const InputDecoration(
                    labelText: 'Identifiant (définitif)',
                    helperText: 'Minuscules, chiffres et tirets',
                  ),
                  validator: (v) => isOrgIdValid(v!.trim())
                      ? null
                      : 'De 3 à 30 minuscules, chiffres ou tirets',
                ),
                DropdownButtonFormField<OfferPlan>(
                  initialValue: _plan,
                  decoration: const InputDecoration(
                    labelText: 'Offre de départ',
                  ),
                  items: [
                    for (final plan in OfferPlan.values)
                      DropdownMenuItem(value: plan, child: Text(plan.label)),
                  ],
                  onChanged: (plan) => setState(() => _plan = plan ?? _plan),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _busy ? null : _create,
                  child: const Text("Créer et inviter l'administrateur"),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _stream,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text('Impossible de charger les organisations.');
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final docs = snapshot.data!.docs;
              if (docs.isEmpty) return const Text('Aucune organisation.');
              return Column(
                children: [
                  for (final doc in docs)
                    Card(
                      child: ListTile(
                        title: Text('${doc.data()['name'] ?? doc.id}'),
                        subtitle: Text(
                          _summary(doc.id, Offer.fromOrganisation(doc.data())),
                        ),
                        onTap: _busy
                            ? null
                            : () => _editOffer(doc.id, doc.data()),
                        trailing: IconButton(
                          tooltip: 'Inviter un administrateur',
                          icon: const Icon(Icons.person_add_alt),
                          onPressed: _busy
                              ? null
                              : () => _run(
                                  () => OrganisationService.instance
                                      .inviteAdmin(doc.id),
                                ),
                        ),
                      ),
                    ),
                  if (docs.length == _limit)
                    TextButton(
                      onPressed: () => setState(() {
                        _limit += ReadLimits.page;
                        _stream = _load();
                      }),
                      child: const Text('Voir plus'),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
