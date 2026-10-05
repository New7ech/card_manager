import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// L'application n'envoie plus rien à Telegram : les rapports sont lus
/// dans l'application par les admins, qui les partagent eux-mêmes.
/// Ce service ne sert plus qu'à effacer la configuration qu'anciennes
/// versions de l'application stockaient sur l'appareil.
class TelegramService {
  static final TelegramService instance = TelegramService._internal();
  TelegramService._internal();

  final _secureStorage = const FlutterSecureStorage();

  static const _legacyKeys = ['telegram_bot_token', 'telegram_chat_id'];

  /// Supprime le token et le chat ID stockés localement par les anciennes
  /// versions. Sans effet s'ils sont absents ; n'échoue jamais.
  Future<void> purgeLegacyLocalConfig() async {
    for (final key in _legacyKeys) {
      try {
        await _secureStorage.delete(key: key);
      } catch (_) {
        // Stockage indisponible : nouvelle tentative au prochain démarrage.
      }
    }
  }
}
