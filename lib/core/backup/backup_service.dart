import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FileOptions;

import '../storage/encrypted_db.dart';
import '../storage/secure_store.dart';
import '../supabase/supabase_service.dart';
import '../../features/chat/local_message_cache.dart';

/// Password-derived encrypted cloud backup so a user's chats and vault survive a reinstall.
///
/// Design (envelope keys): a random 32-byte data key (DK) encrypts every backup payload
/// (message plaintext, vault item metadata/keys). DK is wrapped by a key (KEK) derived from the
/// user's password via PBKDF2 and stored server-side; the server never sees DK or the password.
/// A password change only re-wraps DK — no data is re-encrypted. On reinstall + password login,
/// DK is recovered and the local caches are rebuilt.
///
/// Backups are only readable with the password; a panic wipe deletes them from the server.
class BackupService {
  BackupService._();
  static final instance = BackupService._();

  final _store = SecureStore.instance;
  SupabaseService get _sb => SupabaseService.instance;
  final _cache = LocalMessageCache();

  static const _dkKey = 'backup_dk';
  static const _restoredFlag = 'backup_restored';
  static const _vaultBucket = 'vault';

  static final _aead = Xchacha20.poly1305Aead();
  static final _pbkdf2 = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 100000, bits: 256);

  List<int>? _dk;
  bool get isUnlocked => _dk != null;

  // Guards the full message pull so repeated callers (startup, login, each chat open) don't all
  // re-download the backup. Reset on lock so a re-login re-syncs.
  bool _messagesSynced = false;

  // ───────────────────────── key material ─────────────────────────

  Future<void> loadCached() async {
    try {
      final v = await _store.read(_dkKey);
      if (v != null) _dk = base64.decode(v);
    } catch (_) {}
  }

  void lock() {
    _dk = null;
    _messagesSynced = false;
  }

  static List<int> _rand(int n) {
    final r = Random.secure();
    return List<int>.generate(n, (_) => r.nextInt(256));
  }

  Future<List<int>> _kek(String password, List<int> salt) async {
    final k = await _pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    return k.extractBytes();
  }

  Future<String> _enc(List<int> data, List<int> key) async {
    final box = await _aead.encrypt(data, secretKey: SecretKey(key));
    return jsonEncode({
      'n': base64.encode(box.nonce),
      'm': base64.encode(box.mac.bytes),
      'c': base64.encode(box.cipherText),
    });
  }

  Future<List<int>> _dec(String blob, List<int> key) async {
    final j = jsonDecode(blob) as Map<String, dynamic>;
    final box = SecretBox(base64.decode(j['c'] as String),
        nonce: base64.decode(j['n'] as String), mac: Mac(base64.decode(j['m'] as String)));
    return _aead.decrypt(box, secretKey: SecretKey(key));
  }

  Future<void> _cacheDk(List<int> dk) async {
    _dk = dk;
    await _store.write(_dkKey, base64.encode(dk));
  }

  // ───────────────────────── setup / unlock ─────────────────────────

  /// Called after a successful password sign-in or password set. Ensures a backup identity
  /// exists (creating it the first time), unlocks it, and — once per install — restores the
  /// chats and vault from the server. Best-effort: never throws into the auth flow.
  Future<void> onAuthenticated(String password) async {
    try {
      final uid = _sb.currentUser?.id;
      if (uid == null || password.isEmpty) return;

      final row = await _sb.client
          .from('backup_keys')
          .select()
          .eq('user_id', uid)
          .maybeSingle();

      if (row == null) {
        await _createIdentity(password);
      } else {
        final ok = await _unlockFrom(row, password);
        if (!ok) return; // wrong password for the existing backup — leave it be
      }

      // Always refresh the local message cache from the (complete) server backup. Every message
      // is backed up per-user, so this recovers full chat history on a device that reinstalled,
      // switched, or simply never cached some messages — not just on the first install. Without
      // this, such messages render forever as "[sent]" / "[unable to decrypt]".
      await syncMessagesFromBackup();

      // Once per install: restore the vault (heavier — inserts gallery rows + downloads files),
      // AND push any local data that isn't backed up yet (covers an in-place upgrade from a
      // pre-backup version, where the decrypted messages/vault are still on the device).
      final restored = await _store.read(_restoredFlag);
      if (restored == null) {
        await _restoreVault();
        unawaited(_seedFromLocal()); // push local -> server in the background (can be slow)
        await _store.write(_restoredFlag, '1');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('BackupService.onAuthenticated: $e');
    }
  }

  Future<void> _createIdentity(String password) async {
    final uid = _sb.currentUser!.id;
    final salt = _rand(16);
    final dk = _rand(32);
    final kek = await _kek(password, salt);
    final wrapped = await _enc(dk, kek);
    final verifier = await _enc(utf8.encode('mytodo-verify'), dk);
    await _sb.client.from('backup_keys').upsert({
      'user_id': uid,
      'salt': base64.encode(salt),
      'wrapped_dk': wrapped,
      'verifier': verifier,
    });
    await _cacheDk(dk);
  }

  Future<bool> _unlockFrom(Map<String, dynamic> row, String password) async {
    try {
      final salt = base64.decode(row['salt'] as String);
      final kek = await _kek(password, salt);
      final dk = await _dec(row['wrapped_dk'] as String, kek);
      // Verify the password by decrypting the verifier.
      final v = utf8.decode(await _dec(row['verifier'] as String, dk));
      if (v != 'mytodo-verify') return false;
      await _cacheDk(dk);
      return true;
    } catch (_) {
      return false; // wrong password / corrupt
    }
  }

  /// Re-wrap DK under a new password (keeps the same DK, so backups stay readable).
  Future<void> onPasswordChanged(String newPassword) async {
    try {
      final uid = _sb.currentUser?.id;
      if (uid == null) return;
      if (_dk == null) {
        // No session key — treat as first-time setup.
        await onAuthenticated(newPassword);
        return;
      }
      final row = await _sb.client.from('backup_keys').select('salt').eq('user_id', uid).maybeSingle();
      final salt = row == null ? _rand(16) : base64.decode(row['salt'] as String);
      final kek = await _kek(newPassword, salt);
      final wrapped = await _enc(_dk!, kek);
      final verifier = await _enc(utf8.encode('mytodo-verify'), _dk!);
      await _sb.client.from('backup_keys').upsert({
        'user_id': uid,
        'salt': base64.encode(salt),
        'wrapped_dk': wrapped,
        'verifier': verifier,
      });
    } catch (e) {
      if (kDebugMode) debugPrint('BackupService.onPasswordChanged: $e');
    }
  }

  // ───────────────────────── message backup ─────────────────────────

  /// Back up one message's decrypted text (fire-and-forget).
  Future<void> backupMessage(String messageId, String plaintext) async {
    if (_dk == null) return;
    try {
      final uid = _sb.currentUser?.id;
      if (uid == null) return;
      final enc = await _enc(utf8.encode(plaintext), _dk!);
      await _sb.client.from('message_backup').upsert({
        'user_id': uid,
        'message_id': messageId,
        'body_enc': enc,
      });
    } catch (_) {}
  }

  /// Pull every backed-up message that isn't already in the local plaintext cache, so chat
  /// history is complete on this device. Idempotent and incremental: it only writes messages
  /// that are missing locally, and skips the whole download once a sync has succeeded this
  /// session (pass [force] to override, e.g. after new messages are known to exist server-side).
  /// Safe to call from startup, after login, and whenever a chat opens.
  Future<void> syncMessagesFromBackup({bool force = false}) async {
    if (_messagesSynced && !force) return;
    final uid = _sb.currentUser?.id;
    if (uid == null || _dk == null) return;
    try {
      final db = await EncryptedDb.instance();
      final localRows = await db.query('msg_plain', columns: ['id']);
      final have = {for (final r in localRows) r['id'] as String};
      final rows = await _sb.client
          .from('message_backup')
          .select('message_id, body_enc')
          .eq('user_id', uid);
      for (final r in (rows as List)) {
        final mid = r['message_id'] as String;
        if (have.contains(mid)) continue; // already readable locally
        try {
          final plain = utf8.decode(await _dec(r['body_enc'] as String, _dk!));
          await _cache.put(mid, plain);
        } catch (_) {}
      }
      _messagesSynced = true;
    } catch (_) {
      // Leave _messagesSynced false so a later call retries.
    }
  }

  /// Fetch and decrypt specific backed-up messages by id in a single query, caching any found.
  /// Returns messageId -> plaintext for those present. Used to recover messages this device
  /// couldn't Double-Ratchet-decrypt because they were encrypted for ANOTHER of the user's
  /// devices (e.g. the web app): whichever device could read them uploaded the plaintext here.
  Future<Map<String, String>> fetchMessages(List<String> messageIds) async {
    final out = <String, String>{};
    if (_dk == null || messageIds.isEmpty) return out;
    final uid = _sb.currentUser?.id;
    if (uid == null) return out;
    try {
      final rows = await _sb.client
          .from('message_backup')
          .select('message_id, body_enc')
          .eq('user_id', uid)
          .inFilter('message_id', messageIds);
      for (final r in (rows as List)) {
        try {
          final mid = r['message_id'] as String;
          final plain = utf8.decode(await _dec(r['body_enc'] as String, _dk!));
          await _cache.put(mid, plain);
          out[mid] = plain;
        } catch (_) {}
      }
    } catch (_) {}
    return out;
  }

  // ───────────────────────── vault backup ─────────────────────────

  /// Back up a vault item: upload its ciphertext file (if any) + its encrypted metadata.
  Future<void> backupVaultItem({
    required String id,
    required String name,
    required String type,
    required String keymat,
    required int size,
    String? url,
    String? localPath,
  }) async {
    if (_dk == null) return;
    try {
      final uid = _sb.currentUser?.id;
      if (uid == null) return;
      String? storagePath;
      if (localPath != null && localPath.isNotEmpty) {
        final f = await _readFile(localPath);
        if (f != null) {
          storagePath = '$uid/$id.enc';
          await _sb.client.storage.from(_vaultBucket).uploadBinary(
                storagePath,
                f,
                fileOptions: const FileOptions(contentType: 'application/octet-stream', upsert: true),
              );
        }
      }
      final meta = jsonEncode({'name': name, 'type': type, 'keymat': keymat, 'size': size, 'url': url});
      final metaEnc = await _enc(utf8.encode(meta), _dk!);
      await _sb.client.from('vault_backup').upsert({
        'user_id': uid,
        'item_id': id,
        'type': type,
        'meta_enc': metaEnc,
        'storage_path': storagePath,
      });
    } catch (_) {}
  }

  Future<void> _restoreVault() async {
    final uid = _sb.currentUser?.id;
    if (uid == null || _dk == null) return;
    final rows = await _sb.client.from('vault_backup').select().eq('user_id', uid);
    final db = await EncryptedDb.instance();
    for (final r in (rows as List)) {
      try {
        final id = r['item_id'] as String;
        final existing = await db.query('gallery_items', where: 'id = ?', whereArgs: [id], limit: 1);
        if (existing.isNotEmpty) continue; // already present
        final meta = jsonDecode(utf8.decode(await _dec(r['meta_enc'] as String, _dk!))) as Map<String, dynamic>;
        final storagePath = r['storage_path'] as String?;
        String localPath = '';
        if (storagePath != null && storagePath.isNotEmpty) {
          final bytes = await _sb.client.storage.from(_vaultBucket).download(storagePath);
          localPath = await _writeVaultFile(id, bytes);
        }
        await db.insert('gallery_items', {
          'id': id,
          'path': localPath,
          'name': meta['name'] as String? ?? '',
          'type': meta['type'] as String? ?? (r['type'] as String? ?? 'image'),
          'keymat': meta['keymat'] as String? ?? '',
          'size': meta['size'] as int? ?? 0,
          'created_at': DateTime.now().toIso8601String(),
          'url': meta['url'] as String?,
        });
      } catch (_) {}
    }
  }

  // ───────────────────────── restore / seed ─────────────────────────

  Future<void> restoreAll() async {
    await syncMessagesFromBackup();
    await _restoreVault();
  }

  /// Seed the server backup from whatever is already stored locally (used when a backup identity
  /// is created for an existing, in-use account).
  Future<void> _seedFromLocal() async {
    try {
      final db = await EncryptedDb.instance();
      final msgs = await db.query('msg_plain');
      for (final m in msgs) {
        await backupMessage(m['id'] as String, m['body'] as String);
      }
      final items = await db.query('gallery_items');
      for (final it in items) {
        await backupVaultItem(
          id: it['id'] as String,
          name: it['name'] as String? ?? '',
          type: it['type'] as String? ?? 'image',
          keymat: it['keymat'] as String? ?? '',
          size: it['size'] as int? ?? 0,
          url: it['url'] as String?,
          localPath: it['path'] as String?,
        );
      }
    } catch (_) {}
  }

  // ───────────────────────── panic: server wipe ─────────────────────────

  /// Delete all server-side backups AND the user's own chat/call data. Called by the panic wipe.
  Future<void> wipeServer() async {
    try {
      final uid = _sb.currentUser?.id;
      if (uid == null) return;
      // Remove vault ciphertext files.
      try {
        final listed = await _sb.client.storage.from(_vaultBucket).list(path: uid);
        if (listed.isNotEmpty) {
          await _sb.client.storage.from(_vaultBucket).remove(listed.map((e) => '$uid/${e.name}').toList());
        }
      } catch (_) {}
      // Remove backup + chat rows (RLS scopes to this user).
      await _del('message_backup', 'user_id', uid);
      await _del('vault_backup', 'user_id', uid);
      await _del('backup_keys', 'user_id', uid);
      await _del('messages', 'sender_id', uid);
      await _del('call_logs', 'from_user', uid);
    } catch (_) {}
    try {
      await _store.delete(_dkKey);
      await _store.delete(_restoredFlag);
    } catch (_) {}
    _dk = null;
  }

  Future<void> _del(String table, String col, String val) async {
    try {
      await _sb.client.from(table).delete().eq(col, val);
    } catch (_) {}
  }

  // ───────────────────────── file helpers ─────────────────────────

  Future<Uint8List?> _readFile(String path) async {
    try {
      final f = File(path);
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<String> _writeVaultFile(String id, List<int> bytes) async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/gallery');
    if (!await dir.exists()) await dir.create(recursive: true);
    final path = '${dir.path}/$id.enc';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }
}
