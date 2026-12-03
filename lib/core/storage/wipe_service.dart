import 'dart:io';
import 'package:path_provider/path_provider.dart';

import '../backup/backup_service.dart';
import '../crypto/crypto_engine.dart';
import '../supabase/supabase_service.dart';
import 'encrypted_db.dart';
import 'secure_store.dart';

/// Destroys all local secrets and data. After a wipe the device holds no keys, no decrypted
/// messages and no session — the encrypted DB is deleted and the Keystore entries are cleared,
/// so nothing local is recoverable. Server-side ciphertext remains until deleted separately,
/// but it is unreadable without the (now destroyed) keys.
class WipeService {
  static Future<void> wipeEverything() async {
    // Panic wipe deletes server-side data too: encrypted backups, vault files and the user's own
    // chat/call rows — so a reinstall can NOT bring anything back. (Normal uninstall leaves the
    // backup intact for recovery; only the panic code destroys it.)
    try {
      await BackupService.instance.wipeServer();
    } catch (_) {}
    try {
      await SupabaseService.instance.signOut();
    } catch (_) {}
    await EncryptedDb.wipe();
    await SecureStore.instance.wipe();
    // Drop cached crypto state so a re-setup (without an app restart) rebuilds the store
    // against the fresh DB + new identity instead of the now-deleted one.
    CryptoEngine.instance.reset();
    // Delete the hidden gallery's encrypted files.
    try {
      final base = await getApplicationDocumentsDirectory();
      final gallery = Directory('${base.path}/gallery');
      if (await gallery.exists()) await gallery.delete(recursive: true);
    } catch (_) {}
  }
}
