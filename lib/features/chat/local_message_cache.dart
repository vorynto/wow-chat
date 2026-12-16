import 'package:sqflite_sqlcipher/sqflite.dart';
import '../../core/storage/encrypted_db.dart';

/// Stores decrypted message plaintext by message id in the encrypted local DB.
///
/// Why this exists: a Double-Ratchet message can be decrypted only ONCE — the message key is
/// deleted afterwards. The realtime stream re-emits rows on every change, so we must decrypt a
/// received message a single time and then read it back from here. It also lets our own sent
/// messages (stored encrypted-for-the-recipient on the server) and history survive restarts.
class LocalMessageCache {
  // Process-wide in-memory mirror of msg_plain. The realtime stream re-reads every message on
  // each emission; without this, each emission ran one SQLCipher query PER message (hundreds of
  // decryptions of the DB page cache on every new message), which made the chat sluggish. Keep it
  // static so all repository instances share one cache for the life of the process.
  static final Map<String, String> _mem = {};
  static bool _preloaded = false;

  /// Load the whole plaintext table into memory once, so subsequent [get]s are O(1) and never
  /// touch the database. Cheap: these are short text rows.
  Future<void> preloadAll() async {
    if (_preloaded) return;
    final db = await EncryptedDb.instance();
    final rows = await db.query('msg_plain');
    for (final r in rows) {
      final id = r['id'] as String?;
      final body = r['body'] as String?;
      if (id != null && body != null) _mem[id] = body;
    }
    _preloaded = true;
  }

  Future<void> put(String id, String body) async {
    _mem[id] = body;
    final db = await EncryptedDb.instance();
    await db.insert('msg_plain', {'id': id, 'body': body},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> get(String id) async {
    final cached = _mem[id];
    if (cached != null) return cached;
    final db = await EncryptedDb.instance();
    final rows = await db.query('msg_plain', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    final body = rows.first['body'] as String?;
    if (body != null) _mem[id] = body;
    return body;
  }
}
