import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../config/device_id.dart';
import '../crypto/key_manager.dart';
import 'secure_store.dart';
import 'sqlcipher_key_check.dart';

/// Opens the on-device encrypted (SQLCipher) database. The encryption key lives in
/// Keystore-backed secure storage, so the DB file is useless without the device's Keystore.
///
/// Holds Signal protocol state (sessions/prekeys/identities) and decrypted message plaintext,
/// so chats and sessions survive app restarts.
class EncryptedDb {
  EncryptedDb._();
  static Database? _db;

  static Future<Database>? _opening;

  /// The open database. Callers that arrive while it is still opening share the same attempt.
  static Future<Database> instance() async =>
      _db ?? await (_opening ??= _openOrRepair().whenComplete(() => _opening = null));

  static Future<Database> _openOrRepair() async {
    try {
      return _db = await _open();
    } catch (_) {
      // The plugin reports a wrong key and passing trouble (disk full, ...) with the same
      // message. Only proof that the key is wrong may cost the user this database.
      final key = await SecureStore.instance.databaseKey();
      if (await sqlCipherKeyFits(await _path(), key) != false) rethrow;
    }
    // The saved key doesn't fit this file (see [SecureStore.readOrCreate] for how that happened).
    // The right key exists nowhere, so the contents are lost and every open would fail forever.
    // Start clean instead: the backup restores the chats and vault, and with the old Signal state
    // gone this phone registers as a new device.
    for (final k in const [
      KeyManager.identityKeyName,
      KeyManager.registrationIdName,
      DeviceId.storageKey,
    ]) {
      await SecureStore.instance.delete(k);
    }
    // Vault files are encrypted with keys that were only in that database.
    try {
      final docs = await getApplicationDocumentsDirectory();
      final gallery = Directory('${docs.path}/gallery');
      if (await gallery.exists()) await gallery.delete(recursive: true);
    } catch (_) {}
    await wipe();
    return _db = await _open();
  }

  static Future<String> _path() async =>
      '${(await getApplicationDocumentsDirectory()).path}/wowchat_secure.db';

  static Future<Database> _open() async {
    final path = await _path();
    final key = await SecureStore.instance.databaseKey();
    return openDatabase(
      path,
      password: key,
      version: 4,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE sessions(address TEXT PRIMARY KEY, record BLOB)');
        await db.execute('CREATE TABLE prekeys(id INTEGER PRIMARY KEY, record BLOB)');
        await db.execute('CREATE TABLE signed_prekeys(id INTEGER PRIMARY KEY, record BLOB)');
        await db.execute('CREATE TABLE identities(address TEXT PRIMARY KEY, ikey BLOB)');
        // Decrypted message text by message id (both sent and received). Received messages are
        // decrypted exactly once — re-decrypting would fail after the ratchet advances.
        await db.execute('CREATE TABLE msg_plain(id TEXT PRIMARY KEY, body TEXT)');
        // Per-group sender keys (keyed by "groupId::name:device").
        await db.execute('CREATE TABLE sender_keys(name TEXT PRIMARY KEY, record BLOB)');
        // Groups to which we've already distributed our sender key.
        await db.execute('CREATE TABLE group_distributed(conversation_id TEXT PRIMARY KEY)');
        await _createGallery(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) {
          await db.execute('CREATE TABLE IF NOT EXISTS sender_keys(name TEXT PRIMARY KEY, record BLOB)');
          await db.execute('CREATE TABLE IF NOT EXISTS group_distributed(conversation_id TEXT PRIMARY KEY)');
        }
        if (oldV < 3) {
          await _createGallery(db);
        }
        if (oldV < 4) {
          // Vault now also holds documents and links. Links store their URL in `url`.
          try {
            await db.execute('ALTER TABLE gallery_items ADD COLUMN url TEXT');
          } catch (_) {}
        }
      },
    );
  }

  // Hidden gallery: one row per imported item. The ciphertext file lives at `path`; the
  // per-file key is in `keymat`. Both the DB (SQLCipher) and the files sit in app-private
  // storage, so nothing is readable without the Keystore-held DB key.
  static Future<void> _createGallery(Database db) async {
    await db.execute(
      'CREATE TABLE gallery_items('
      'id TEXT PRIMARY KEY, path TEXT, name TEXT, type TEXT, keymat TEXT, '
      'size INTEGER, created_at TEXT, url TEXT)',
    );
  }

  /// Panic wipe: delete the encrypted database file entirely.
  static Future<void> wipe() async {
    final path = await _path();
    await _db?.close();
    _db = null;
    await deleteDatabase(path);
    // Remove SQLCipher side-files too. If a `-wal`/`-shm` encrypted with the OLD key survived,
    // reopening with a freshly-generated key would fail ("file is not a database").
    for (final suffix in const ['-wal', '-shm', '-journal']) {
      try {
        final f = File('$path$suffix');
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }
}
