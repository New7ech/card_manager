import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

import '../core/services/file_service.dart';
import '../core/services/hash_service.dart';
import '../core/services/pdf_service.dart';
import '../core/services/private_pdfs.dart';
import 'ocr_report.dart';
import 'offer_banner.dart';
import '../core/services/auth_service.dart';
import '../core/services/batch_service.dart';
import '../core/services/card_identifier.dart';
import '../core/services/card_text_reader.dart';
import '../core/services/database_service.dart';
import '../core/services/role_policy.dart';
import '../core/services/student_draft_store.dart';
import 'admin_screen.dart';
import 'duplication_dialog.dart';
import 'my_account_screen.dart';
import 'my_batches_screen.dart';
import 'role_guard.dart';
import 'student_batch_screen.dart';
import 'traceability_notice.dart';

const _logoAsset = 'assets/images/card_manager_logo.png';

class MainMenuScreen extends StatefulWidget {
  const MainMenuScreen({super.key});

  @override
  State<MainMenuScreen> createState() => _MainMenuScreenState();
}

class _MainMenuScreenState extends State<MainMenuScreen> {
  final ImagePicker _picker = ImagePicker();
  bool _isLoading = false;
  String _progressMessage = '';
  StreamSubscription? _profileSubscription;

  @override
  void initState() {
    super.initState();
    // Le menu se reconstruit dès que le rôle change côté Firestore.
    _profileSubscription = AuthService.instance.profileChanges.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _profileSubscription?.cancel();
    super.dispose();
  }

  // Contrôle de rôle en tête de chaque méthode métier : cacher un bouton ne
  // suffit pas, l'action elle-même refuse un rôle non autorisé.
  bool _ensureAllowed(AppAction action) {
    try {
      AuthService.instance.requirePermission(action);
      return true;
    } on AccessDeniedException catch (e) {
      _showSnackBar(e.message);
      return false;
    }
  }

  void _setLoading(bool value, [String message = '']) {
    if (!mounted) return;
    setState(() {
      _isLoading = value;
      _progressMessage = message;
    });
  }

  // Affiche un bottom sheet pour choisir galerie ou dossier,
  // puis retourne la liste de fichiers sélectionnés.
  /// [realFolder] : comme le nettoyage des doublons, demande « Accès à tous
  /// les fichiers » et lit le vrai dossier (chemins réels), pour pouvoir
  /// ranger ensuite les cartes déjà imprimées à côté des originaux.
  Future<List<XFile>?> _pickImages({
    bool singleOnly = false,
    bool realFolder = false,
  }) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _SourceSheet(singleOnly: singleOnly),
    );
    if (choice == null) return null;

    if (choice == 'gallery') {
      if (singleOnly) {
        final image = await _picker.pickImage(source: ImageSource.gallery);
        return image == null ? null : [image];
      } else {
        final images = await _picker.pickMultiImage();
        return images.isEmpty ? null : images;
      }
    } else {
      try {
        final List<XFile>? files;
        if (realFolder && !kIsWeb) {
          final access = await _requestFullStorageAccess(
            'pour ranger automatiquement les cartes deja imprimees retirees '
            'du lot dans un dossier « ${StudentBatchScreen.alreadyPrintedFolder} » '
            'a cote des originaux.\n\n'
            'Sans cette permission, elles seront seulement copiees dans un '
            'dossier de l\'application, sans deplacer les originaux.',
          );
          if (access == null) return null;
          final selection = await FileService.pickFolder(hasFullAccess: access);
          // Les cartes déjà rangées ne sont pas réimportées.
          files = selection?.files
              .where(
                (f) => !FileService.isInFolder(
                  f.path,
                  StudentBatchScreen.alreadyPrintedFolder,
                ),
              )
              .map((f) => XFile(f.path))
              .toList();
        } else {
          files = await FileService.pickImagesFromFolder();
        }
        if (files == null) return null; // annulation
        if (files.isEmpty) {
          _showSnackBar(
            'Aucune image trouvée dans ce dossier (jpg, png, webp…).',
          );
          return null;
        }
        _showSnackBar('${files.length} image(s) trouvée(s) dans le dossier.');
        if (singleOnly) return [files.first];
        return files;
      } catch (e) {
        _showSnackBar(_friendlyError(e));
        return null;
      }
    }
  }

  // « Classer carte d'étudiant » : import puis écran de lot (identification,
  // historique central, décisions de réimpression, PDF).
  Future<void> _handleClasser() async {
    if (!_ensureAllowed(AppAction.classerCarteEtudiant)) return;

    // Brouillon préparé (éventuellement hors ligne) non terminé : reprise.
    final saved = await StudentDraftStore.instance.load();
    if (!mounted) return;
    if (saved != null && saved.sourcePaths.isNotEmpty) {
      final resume = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Brouillon en cours'),
          content: Text(
            'Un lot de ${saved.sourcePaths.length} carte(s) n\'est pas '
            'termine (etat : ${saved.status.label}). Le reprendre ?'
            '${saved.batchId == null ? '' : '\n\nSi vous commencez un nouveau lot, celui-ci reste '
                      'consultable dans « Mes lots en cours ».'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Nouveau lot'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Reprendre'),
            ),
          ],
        ),
      );
      if (resume == null || !mounted) return;
      if (resume) {
        await _openStudentBatch(StudentBatchScreen(saved: saved));
        return;
      }
      await StudentDraftStore.instance.clear();
    }

    final files = await _pickImages(realFolder: true);
    if (files == null || !mounted) return;
    await _openStudentBatch(StudentBatchScreen(files: files));
  }

  Future<void> _openStudentBatch(StudentBatchScreen screen) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            RoleGuard(action: AppAction.classerCarteEtudiant, child: screen),
      ),
    );
  }

  Future<void> _handleMyBatches() async {
    if (!_ensureAllowed(AppAction.classerCarteEtudiant)) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const RoleGuard(
          action: AppAction.classerCarteEtudiant,
          child: MyBatchesScreen(),
        ),
      ),
    );
  }

  /// Sur Android : demande MANAGE_EXTERNAL_STORAGE pour accéder aux vrais
  /// chemins (déplacement des fichiers dans le dossier d'origine). Retourne
  /// true si accordé, false pour continuer sans, `null` si l'utilisateur part
  /// dans les paramètres. [why] complète « … est nécessaire ».
  Future<bool?> _requestFullStorageAccess(String why) async {
    if (!Platform.isAndroid) return false;
    var status = await Permission.manageExternalStorage.status;
    if (!status.isGranted) {
      status = await Permission.manageExternalStorage.request();
    }
    if (status.isGranted) return true;
    if (!mounted) return null;
    // Proposer de continuer en mode limité ou d'ouvrir les paramètres.
    final goToSettings = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Permission requise'),
        content: Text(
          'L\'autorisation "Accès à tous les fichiers" est nécessaire $why',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Continuer sans'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Ouvrir Paramètres'),
          ),
        ],
      ),
    );
    if (goToSettings == true) {
      await openAppSettings();
      return null;
    }
    return false;
  }

  Future<void> _handleDoublons() async {
    if (!_ensureAllowed(AppAction.maintenance)) return;
    if (kIsWeb) {
      _showSnackBar(
        'Nettoyage des doublons disponible sur Android uniquement.',
      );
      return;
    }
    final hasFullAccess = await _requestFullStorageAccess(
      'pour supprimer automatiquement les doublons.\n\n'
      'Sans cette permission, les doublons seront seulement copiés '
      'dans un dossier visible, sans suppression des originaux.',
    );
    if (hasFullAccess == null) return;

    // Sélection du dossier — retourne aussi le chemin racine pour y créer le dossier doublons.
    FolderSelection? selection;
    try {
      selection = await FileService.pickFolder(hasFullAccess: hasFullAccess);
    } catch (e) {
      _showErrorDialog('Erreur d\'accès au dossier', e.toString());
      return;
    }
    if (selection == null) return; // annulation

    if (selection.files.isEmpty) {
      final extFound = selection.foundExtensions.isEmpty
          ? 'aucune'
          : selection.foundExtensions.join(', ');
      _showErrorDialog(
        'Aucun fichier supporté',
        'Dossier : ${selection.root.path}\n'
            'Fichiers trouvés : ${selection.totalScanned}\n'
            'Extensions détectées : $extFound\n\n'
            'Extensions acceptées : jpg, jpeg, png, webp, bmp, gif, '
            'tiff, heic, heif, pdf.',
      );
      return;
    }

    try {
      _setLoading(true, 'Analyse de ${selection.files.length} fichier(s)…');
      final result = await HashService.processDuplicates(
        selection.files.map((f) => XFile(f.path)).toList(),
        onProgress: (d, t) =>
            _setLoading(true, 'Empreintes : $d / $t fichiers…'),
      );

      if (result.duplicates.isEmpty) {
        _setLoading(false);
        if (!mounted) return;
        _showInfoDialog(
          'Aucun doublon',
          '${selection.files.length} fichier(s) analysé(s)\n'
              'Aucun doublon détecté.',
        );
        return;
      }

      _setLoading(
        true,
        'Déplacement de ${result.duplicates.length} doublon(s)…',
      );

      // Avec MANAGE_EXTERNAL_STORAGE : selection.root est le vrai dossier,
      // on y crée le sous-dossier doublons et on supprime les originaux.
      // Sans la permission : on copie vers le stockage externe visible.
      Directory targetParent = selection.root;
      if (Platform.isAndroid && !hasFullAccess) {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) targetParent = extDir;
      }
      final canRemoveOriginals = !Platform.isAndroid || hasFullAccess;

      final moveResult = await FileService.moveDuplicatesToFolder(
        result.duplicates.map((x) => File(x.path)).toList(),
        targetParent: targetParent,
        deleteOriginal: canRemoveOriginals,
      );

      _setLoading(false);
      if (!mounted) return;

      final currentUser = AuthService.instance.currentUser;
      final username = currentUser?.username ?? 'Inconnu';

      // Log activity
      await DatabaseService.instance.logActivity(
        username,
        'Nettoyage',
        'Nettoyage de doublons dans: ${selection.root.path}. ${result.duplicates.length} doublons traites.',
      );

      final ok = moveResult.errors.isEmpty;
      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          title: Text(
            ok
                ? (canRemoveOriginals
                      ? 'Doublons supprimés'
                      : 'Doublons sauvegardés')
                : 'Opération partielle',
          ),
          content: SingleChildScrollView(
            child: Text(
              'Fichiers analysés : ${selection!.files.length}\n'
              'Uniques conservés : ${result.uniqueFiles.length}\n'
              'Doublons ${canRemoveOriginals ? 'supprimés' : 'copiés'} : '
              '${moveResult.moved} / ${result.duplicates.length}\n'
              '\nDossier créé :\n${moveResult.folderPath}'
              '${!canRemoveOriginals ? '\n\nLes fichiers originaux sont toujours dans votre galerie. Supprimez-les manuellement si souhaité.' : ''}'
              '${ok ? '' : '\n\nEchecs :\n${moveResult.errors.join('\n')}'}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } catch (e) {
      _setLoading(false);
      if (!mounted) return;
      _showErrorDialog('Erreur', e.toString());
    }
  }

  void _showInfoDialog(String title, String message) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _showErrorDialog(String title, String message) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleDupliquer() async {
    if (!_ensureAllowed(AppAction.classerCarteVisite)) return;
    final request = await askDuplication(context);
    if (request == null) return;
    final count = request.copies;

    final files = await _pickImages(singleOnly: true);
    if (files == null) return;

    // Traçage dans Firestore AVANT génération : sans connexion, pas de PDF.
    try {
      _setLoading(true, 'Contrôle et enregistrement de la duplication...');
      final hash = await HashService.calculateSha256(files.first);
      final read = await CardTextReader.read(files.first.path);
      await BatchService.instance.recordDuplication(
        copies: count,
        fingerprint: CardIdentifier.fromFingerprint(hash).value,
        reason: request.reason,
        studentCardRead: read != null,
      );
    } on BatchException catch (e) {
      _setLoading(false);
      _showSnackBar(e.message);
      return;
    } on AccessDeniedException catch (e) {
      _setLoading(false);
      _showSnackBar(e.message);
      return;
    } catch (e) {
      // Image illisible : rien n'est tracé, aucun PDF.
      _setLoading(false);
      _showSnackBar(_friendlyError(e));
      return;
    }

    try {
      _setLoading(true, 'Génération du PDF ($count copies)...');
      final duplicatedList = List.generate(count, (_) => files.first);

      final bytes = await PdfService.generateCardGridPdf(duplicatedList);
      final fileName =
          'carte_visite_${count}x_${DateTime.now().millisecondsSinceEpoch}.pdf';
      final XFile pdfFile;
      if (kIsWeb) {
        // Navigateur : pas de dossier de l'application, PDF gardé en mémoire.
        pdfFile = XFile.fromData(
          bytes,
          name: fileName,
          mimeType: 'application/pdf',
        );
      } else {
        final file = await PrivatePdfs.instance.write(fileName, bytes);
        pdfFile = XFile(file.path);
      }

      _setLoading(false);
      if (!mounted) return;

      final currentUser = AuthService.instance.currentUser;
      final username = currentUser?.username ?? 'Inconnu';

      // Journal local ; compteur et flux Firestore écrits par recordDuplication.
      final details = 'Generation de PDF avec $count copies d\'une carte.';
      await DatabaseService.instance.logActivity(
        username,
        'Duplication',
        details,
        count: count,
      );

      _showCompletionDialog(
        title: 'Duplication terminée',
        content: 'Un PDF avec $count copies de votre carte a été généré.',
        fileToShare: pdfFile,
      );
    } catch (e) {
      _setLoading(false);
      _showSnackBar(_friendlyError(e));
    }
  }

  static const _ocrChannel = MethodChannel('com.cardmanager.card_manager/ocr');

  Future<void> _handleOcr() async {
    if (!_ensureAllowed(AppAction.scannerPdf)) return;
    if (kIsWeb) {
      _showSnackBar('Le scanner OCR est disponible sur Android uniquement.');
      return;
    }
    try {
      final String? jsonString = await _ocrChannel.invokeMethod('startOcrScan');
      if (jsonString != null) {
        final Map<String, dynamic> result = json.decode(jsonString);
        if (result['success'] == true) {
          _showOcrResultDialog(result);
        }
      }
    } on PlatformException catch (e) {
      _showSnackBar("Erreur lors de l'ouverture du scanner : ${e.message}");
    } catch (e) {
      _showSnackBar("Erreur lors de la récupération des données : $e");
    }
  }

  void _showOcrResultDialog(Map<String, dynamic> result) {
    final int total = result['total_cards'] ?? 0;
    final List<dynamic> students = result['students'] ?? [];

    final currentUser = AuthService.instance.currentUser;
    final username = currentUser?.username ?? 'Inconnu';

    // Log activity
    final details =
        'Scan PDF OCR : $total cartes importees, ${students.length} etudiants reconnus.';
    DatabaseService.instance.logActivity(
      username,
      'OCR',
      details,
      count: total,
    );
    AuthService.instance.syncActivityToFirestore('OCR', details, total);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.document_scanner, color: Colors.purple.shade600),
            const SizedBox(width: 10),
            const Text('Résultats Importés'),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Nombre total de cartes : $total',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              Text(
                'Étudiants reconnus : ${students.length}',
                style: TextStyle(
                  color: Colors.green.shade700,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Liste des étudiants :',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: students.length,
                  itemBuilder: (context, index) {
                    final student = students[index];
                    final nom = student['nom'] ?? 'NON RECONNU';
                    final prenom = student['prenom'] ?? 'NON RECONNU';
                    final page = student['page'] ?? 0;
                    final pos = student['index'] ?? 0;
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: Colors.purple.shade50,
                      child: ListTile(
                        dense: true,
                        title: Text(
                          '$nom $prenom',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text('Page $page • Position $pos'),
                        leading: CircleAvatar(
                          backgroundColor: Colors.purple.shade200,
                          radius: 14,
                          child: Text(
                            '${index + 1}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fermer'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.share),
            label: const Text('Partager le Rapport'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.purple.shade600,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final withNames = await askOcrReportNames(ctx);
              if (withNames == null || !ctx.mounted) return;
              SharePlus.instance.share(
                ShareParams(
                  text: ocrReportText(result, withNames: withNames),
                  subject: 'Rapport OCR Étudiants',
                ),
              );
              Navigator.pop(ctx);
            },
          ),
        ],
      ),
    );
  }

  void _showCompletionDialog({
    required String title,
    required String content,
    required XFile fileToShare,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              PrivatePdfs.instance.delete(kIsWeb ? null : fileToShare.path);
            },
            child: const Text('Fermer'),
          ),
          if (kIsWeb)
            ElevatedButton.icon(
              icon: const Icon(Icons.download),
              label: const Text('Télécharger le PDF'),
              onPressed: () {
                // Navigateur : téléchargement (dossier Téléchargements).
                fileToShare.saveTo(fileToShare.name);
                Navigator.pop(context);
              },
            )
          else
            ElevatedButton.icon(
              icon: const Icon(Icons.share),
              label: const Text('Partager le PDF'),
              onPressed: () async {
                Navigator.pop(context);
                try {
                  await SharePlus.instance.share(
                    ShareParams(
                      files: [fileToShare],
                      text: 'Voici mon PDF généré !',
                    ),
                  );
                } catch (_) {
                  _showSnackBar('Partage indisponible sur cet appareil.');
                } finally {
                  await PrivatePdfs.instance.delete(fileToShare.path);
                }
              },
            ),
        ],
      ),
    );
  }

  void _showSnackBar(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _friendlyError(Object e) {
    final msg = e.toString();
    if (msg.contains('permission') || msg.contains('Permission')) {
      return 'Accès refusé — vérifiez les permissions de l\'application.';
    }
    if (msg.contains('storage') || msg.contains('disk')) {
      return 'Espace disque insuffisant.';
    }
    if (msg.contains('FileSystemException')) {
      return 'Erreur de lecture du fichier image.';
    }
    return 'Une erreur est survenue. Réessayez.';
  }

  Widget _buildUserBar(BuildContext context) {
    final currentUser = AuthService.instance.currentUser;
    final role = AppRole.tryParse(currentUser?.role);
    final isAdmin = role == AppRole.admin;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Tooltip(
              message: 'Mon compte',
              child: InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const MyAccountScreen()),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: isAdmin
                          ? Colors.purple.shade50
                          : Colors.blue.shade50,
                      radius: 18,
                      child: Icon(
                        isAdmin ? Icons.admin_panel_settings : Icons.person,
                        color: isAdmin ? Colors.purple : Colors.blue,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            currentUser?.username ?? 'Utilisateur',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          Text(
                            '${role?.label ?? 'Aucun role'} · ${currentUser?.orgId ?? ''}',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.grey.shade600,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(
            children: [
              if (isAdmin)
                IconButton(
                  icon: const Icon(Icons.settings, color: Colors.purple),
                  tooltip: 'Administration',
                  onPressed: () {
                    Navigator.of(context)
                        .push(
                          MaterialPageRoute(
                            builder: (_) => const RoleGuard(
                              action: AppAction.administration,
                              child: AdminScreen(),
                            ),
                          ),
                        )
                        .then((_) {
                          setState(() {});
                        });
                  },
                ),
              IconButton(
                icon: Icon(
                  Icons.policy_outlined,
                  color: Colors.blueGrey.shade600,
                ),
                tooltip: 'Tracabilite',
                onPressed: () => showTraceabilityNotice(context),
              ),
              IconButton(
                icon: const Icon(Icons.logout, color: Colors.red),
                tooltip: 'Deconnexion',
                onPressed: () async {
                  await AuthService.instance.logout();
                  if (context.mounted) {
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;

    return Scaffold(
      backgroundColor: const Color(0xFFF2F4F8),
      body: Stack(
        children: [
          SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildUserBar(context),
                  const SizedBox(height: 16),
                  _buildHeader(),
                  const SizedBox(height: 32),
                  const OfferBanner(),
                  ..._buildMenuForRole(),
                  const SizedBox(height: 28),
                  _buildInfoBanner(),
                ],
              ),
            ),
          ),
          if (_isLoading) _buildLoadingOverlay(primary),
        ],
      ),
    );
  }

  // ── Widgets de construction ──────────────────────────────────────────────

  // Menu filtré par rôle (voir RolePolicy) : admin = tout ; imprimerie =
  // visite ; user = étudiant + scanner PDF ; sinon aucun accès.
  List<Widget> _buildMenuForRole() {
    final role = AuthService.instance.currentUser?.role;
    if (AppRole.tryParse(role) == null) {
      return [_buildNoRoleBanner()];
    }

    final widgets = <Widget>[_sectionLabel('Actions')];
    void addCard(Widget card) {
      widgets
        ..add(const SizedBox(height: 12))
        ..add(card);
    }

    if (RolePolicy.can(role, AppAction.classerCarteEtudiant)) {
      addCard(
        _buildActionCard(
          title: "Classer carte d'étudiant",
          subtitle: 'Supprime les doublons et génère un PDF A4 en grille.',
          icon: Icons.grid_view_rounded,
          color: Colors.blue.shade600,
          onTap: _handleClasser,
        ),
      );
      addCard(
        _buildActionCard(
          title: 'Mes lots en cours',
          subtitle: "Confirmer l'impression d'un lot enregistre ou envoye.",
          icon: Icons.pending_actions_rounded,
          color: Colors.indigo.shade400,
          onTap: _handleMyBatches,
        ),
      );
    }
    if (RolePolicy.can(role, AppAction.scannerPdf)) {
      addCard(
        _buildActionCard(
          title: 'Scanner PDF de cartes',
          subtitle:
              'Extrait automatiquement les noms et prénoms depuis un PDF.',
          icon: Icons.document_scanner_rounded,
          color: Colors.purple.shade600,
          onTap: _handleOcr,
        ),
      );
    }
    if (RolePolicy.can(role, AppAction.classerCarteVisite)) {
      addCard(
        _buildActionCard(
          title: 'Classer carte de visite',
          subtitle: "Génère un PDF avec 1 à 30 copies d'une seule carte.",
          icon: Icons.copy_all_rounded,
          color: Colors.orange.shade700,
          onTap: _handleDupliquer,
        ),
      );
    }
    if (RolePolicy.can(role, AppAction.maintenance)) {
      widgets
        ..add(const SizedBox(height: 28))
        ..add(_sectionLabel('Maintenance'));
      addCard(
        _buildActionCard(
          title: 'Nettoyer les doublons',
          subtitle:
              'Analyse un dossier (images + PDF) et déplace les doublons.',
          icon: Icons.cleaning_services_rounded,
          color: Colors.green.shade600,
          onTap: _handleDoublons,
        ),
      );
    }
    return widgets;
  }

  Widget _buildNoRoleBanner() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Row(
        children: [
          Icon(Icons.lock_outline, color: Colors.orange.shade800),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              RolePolicy.noRoleMessage,
              style: TextStyle(fontSize: 14, color: Colors.orange.shade900),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [Colors.blue.shade800, Colors.blue.shade500],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.blue.shade200,
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Image.asset(_logoAsset, height: 230, fit: BoxFit.contain),
          ),
          const SizedBox(height: 16),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Gestion Carte Etudiant',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 5),
              Text(
                'Simple, securisee et efficace',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label) {
    return Text(
      label.toUpperCase(),
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Colors.grey.shade500,
        letterSpacing: 1.2,
      ),
    );
  }

  Widget _buildActionCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    final disabled = _isLoading;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      elevation: 0,
      child: InkWell(
        onTap: disabled ? null : onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: disabled ? 0.05 : 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  icon,
                  size: 28,
                  color: disabled ? Colors.grey.shade400 : color,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: disabled
                            ? Colors.grey.shade400
                            : Colors.grey.shade900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade500,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: disabled ? Colors.grey.shade200 : Colors.grey.shade400,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInfoBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.blue.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.blue.shade100),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: Colors.blue.shade400,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Chaque action propose de choisir entre la galerie ou un dossier entier.',
              style: TextStyle(fontSize: 13, color: Colors.blue.shade700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingOverlay(Color primary) {
    return Container(
      color: Colors.black38,
      child: Center(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 48),
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: primary),
              if (_progressMessage.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  _progressMessage,
                  style: const TextStyle(fontSize: 14),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ── Bottom sheet de sélection de source ─────────────────────────────────────

class _SourceSheet extends StatelessWidget {
  final bool singleOnly;

  const _SourceSheet({required this.singleOnly});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 22),
          const Text(
            'Source des images',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            singleOnly
                ? 'Choisissez où importer la carte.'
                : 'Choisissez où importer les images.',
            style: TextStyle(color: Colors.grey.shade500, fontSize: 14),
          ),
          const SizedBox(height: 20),
          _SourceTile(
            icon: Icons.photo_library_rounded,
            color: Colors.blue.shade600,
            title: 'Depuis la galerie',
            subtitle: singleOnly
                ? 'Sélectionner 1 image'
                : 'Sélectionner plusieurs images',
            value: 'gallery',
          ),
          const SizedBox(height: 12),
          _SourceTile(
            icon: Icons.folder_rounded,
            color: Colors.orange.shade700,
            title: 'Depuis un dossier',
            subtitle: 'Importer toutes les images d\'un dossier',
            value: 'folder',
          ),
        ],
      ),
    );
  }
}

class _SourceTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String value;

  const _SourceTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => Navigator.pop(context, value),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: color.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}
