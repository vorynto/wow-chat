import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' show ConflictAlgorithm;
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException, FileOptions;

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

      // Once per install: push any local messages that aren't backed up yet (covers an in-place
      // upgrade from a pre-backup version). The vault has its own repeatable two-way sync.
      final restored = await _store.read(_restoredFlag);
      if (restored == null) {
        unawaited(_seedFromLocal()); // push local -> server in the background (can be slow)
        await _store.write(_restoredFlag, '1');
      }
      unawaited(syncVault()); // in the background, so sign-in doesn't wait for file downloads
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
    // insert, not upsert: overwriting an existing key would make the whole backup unreadable.
    await _sb.client.from('backup_keys').insert({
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
      final rows = await _allRows('message_backup', 'message_id, body_enc', 'message_id', uid);
      for (final r in rows) {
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

  /// Bumped whenever a sync adds or removes vault items, so an open vault can refresh.
  final vaultRevision = ValueNotifier<int>(0);
  final vaultStatus = ValueNotifier<VaultSyncStatus>(const VaultSyncStatus());

  Future<void>? _vaultSync;
  final _uploading = <String>{};

  /// Every row of one of my backup tables. The API caps a single response (1000 rows by
  /// default), so page through; otherwise the newest or oldest entries silently go missing.
  Future<List<Map<String, dynamic>>> _allRows(
      String table, String columns, String key, String uid) async {
    final out = <Map<String, dynamic>>[];
    while (true) {
      final page = await _sb.client
          .from(table)
          .select(columns)
          .eq('user_id', uid)
          .order(key, ascending: true)
          .range(out.length, out.length + 999);
      out.addAll((page as List).cast<Map<String, dynamic>>());
      if (page.isEmpty) return out;
    }
  }

  /// Unlock the backup from the vault screen when this device has no backup key (it was signed in
  /// before backups existed, or the key was lost). Returns false if the password doesn't match.
  Future<bool> unlockWithPassword(String password) async {
    final user = _sb.currentUser;
    if (user == null || password.isEmpty) return false;
    final row =
        await _sb.client.from('backup_keys').select().eq('user_id', user.id).maybeSingle();
    if (row != null) {
      if (!await _unlockFrom(row, password)) return false;
    } else {
      // Nothing backed up yet. Check the password first, or a typo would become the backup key.
      try {
        await _sb.client.auth.signInWithPassword(email: user.email, password: password);
      } on AuthException {
        return false;
      }
      await _createIdentity(password);
    }
    unawaited(syncMessagesFromBackup(force: true));
    unawaited(syncVault());
    return true;
  }

  /// Bring this device's vault and the encrypted server backup into step, both ways: download
  /// what's missing here, upload what's missing there, and carry deletions across. Repeatable:
  /// each run only handles what is still outstanding, so an interrupted restore just continues
  /// next time. Overlapping calls share one run.
  Future<void> syncVault() =>
      _vaultSync ??= _runVaultSync().whenComplete(() => _vaultSync = null);

  Future<void> _runVaultSync() async {
    final uid = _sb.currentUser?.id;
    if (uid == null) return;
    if (_dk == null) {
      vaultStatus.value = const VaultSyncStatus(locked: true);
      return;
    }
    vaultStatus.value = const VaultSyncStatus(running: true);
    var failed = 0;
    var done = 0;
    try {
      final db = await EncryptedDb.instance();
      final remote = await _allRows(
          'vault_backup', 'item_id, type, meta_enc, storage_path, created_at', 'item_id', uid);
      final local = {
        for (final r in await db.query('gallery_items')) r['id'] as String: r,
      };
      final remoteIds = {for (final r in remote) r['item_id'] as String};

      final downloads = <Map<String, dynamic>>[];
      for (final r in remote) {
        final id = r['item_id'] as String;
        final mine = local[id];
        if (r['type'] == vaultDeleted) {
          if (mine?['type'] != vaultDeleted) {
            await _applyRemoteDelete(id, r, mine);
            vaultRevision.value++;
          }
        } else if (mine == null) {
          downloads.add(r);
        } else if (mine['type'] == vaultDeleted) {
          // Deleted here while offline: finish the job on the server.
          if (!await deleteVaultItem(id, mine['url'] as String? ?? '')) failed++;
        } else if ((mine['path'] as String? ?? '').isNotEmpty &&
            !await File(mine['path'] as String).exists()) {
          downloads.add(r); // the row survived but its file didn't
        }
      }
      // Newest first, so recent items show up straight away.
      downloads.sort((a, b) => (b['created_at'] as String).compareTo(a['created_at'] as String));
      final uploads = [
        for (final e in local.entries)
          if (e.value['type'] != vaultDeleted && !remoteIds.contains(e.key)) e.value,
      ];
      final total = downloads.length + uploads.length;

      for (final r in downloads) {
        if (_dk == null) return;
        vaultStatus.value = VaultSyncStatus(running: true, done: done, total: total);
        try {
          await _restoreItem(r);
          vaultRevision.value++;
        } catch (e) {
          failed++;
          if (kDebugMode) debugPrint('vault restore failed: $e');
        }
        done++;
      }
      for (final it in uploads) {
        if (_dk == null) return;
        vaultStatus.value = VaultSyncStatus(running: true, done: done, total: total);
        final ok = await backupVaultItem(
          id: it['id'] as String,
          name: it['name'] as String? ?? '',
          type: it['type'] as String? ?? 'image',
          keymat: it['keymat'] as String? ?? '',
          size: it['size'] as int? ?? 0,
          url: it['url'] as String?,
          localPath: it['path'] as String?,
          createdAt: it['created_at'] as String?,
        );
        if (!ok) failed++;
        done++;
      }
      vaultStatus.value = VaultSyncStatus(failed: failed);
    } catch (e) {
      if (kDebugMode) debugPrint('BackupService.syncVault: $e');
      vaultStatus.value = const VaultSyncStatus(offline: true);
    } finally {
      if (vaultStatus.value.running) vaultStatus.value = const VaultSyncStatus();
    }
  }

  Future<void> _restoreItem(Map<String, dynamic> r) async {
    final id = r['item_id'] as String;
    final meta =
        jsonDecode(utf8.decode(await _dec(r['meta_enc'] as String, _dk!))) as Map<String, dynamic>;
    final storagePath = r['storage_path'] as String?;
    var path = '';
    if (storagePath != null && storagePath.isNotEmpty) {
      final bytes = await _sb.client.storage.from(_vaultBucket).download(storagePath);
      // Own file name: the same chat photo may be saved to `<id>.enc` (under a different key)
      // while this download runs, and sharing the file would corrupt one of the two.
      path = await _writeVaultFile('${id}_${_token()}', bytes);
    }
    final row = {
      'path': path,
      'name': meta['name'] as String? ?? '',
      'type': meta['type'] as String? ?? (r['type'] as String? ?? 'image'),
      'keymat': meta['keymat'] as String? ?? '',
      'size': (meta['size'] as num?)?.toInt() ?? 0,
      'created_at': meta['at'] as String? ??
          DateTime.parse(r['created_at'] as String).toLocal().toIso8601String(),
      'url': meta['url'] as String?,
    };
    final db = await EncryptedDb.instance();
    final kept = await db.transaction((txn) async {
      final now = await txn.query('gallery_items', where: 'id = ?', whereArgs: [id], limit: 1);
      if (now.isEmpty) {
        await txn.insert('gallery_items', {'id': id, ...row});
        return true;
      }
      final p = now.first['path'] as String? ?? '';
      if (now.first['type'] == vaultDeleted || p.isEmpty || await File(p).exists()) return false;
      await txn.update('gallery_items', row, where: 'id = ?', whereArgs: [id]);
      return true;
    });
    if (!kept && path.isNotEmpty) await _deleteFile(path);
  }

  Future<void> _applyRemoteDelete(
      String id, Map<String, dynamic> r, Map<String, Object?>? mine) async {
    String? url;
    try {
      final meta = jsonDecode(utf8.decode(await _dec(r['meta_enc'] as String, _dk!)));
      url = (meta as Map<String, dynamic>)['url'] as String?;
    } catch (_) {}
    final db = await EncryptedDb.instance();
    await db.insert('gallery_items', vaultTombstone(id, url),
        conflictAlgorithm: ConflictAlgorithm.replace);
    final path = mine?['path'] as String? ?? '';
    if (path.isNotEmpty) await _deleteFile(path);
  }

  /// Marker type for an item the user deleted. The row stays (without name, key or file) on the
  /// device and the server so neither the backup nor the chat mirroring brings the item back.
  static const vaultDeleted = 'deleted';

  static Map<String, Object?> vaultTombstone(String id, String? urlHash) => {
        'id': id,
        'path': '',
        'name': '',
        'type': vaultDeleted,
        'keymat': '',
        'size': 0,
        'created_at': DateTime.now().toIso8601String(),
        'url': urlHash,
      };

  static String _token() =>
      _rand(6).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  Future<Map<String, dynamic>?> _vaultRow(String uid, String id) => _sb.client
      .from('vault_backup')
      .select('type, storage_path')
      .eq('user_id', uid)
      .eq('item_id', id)
      .maybeSingle();

  /// Back up a vault item: upload its ciphertext file (if any) + its encrypted metadata.
  /// Returns whether the item is safely on the server; [syncVault] retries the ones that aren't.
  Future<bool> backupVaultItem({
    required String id,
    required String name,
    required String type,
    required String keymat,
    required int size,
    String? url,
    String? localPath,
    String? createdAt,
  }) async {
    final uid = _sb.currentUser?.id;
    if (_dk == null || uid == null) return false;
    if (!_uploading.add(id)) return true; // already on its way
    try {
      final old = await _vaultRow(uid, id);
      if (old?['type'] == vaultDeleted) return true; // removed on another device
      String? storagePath;
      if (localPath != null && localPath.isNotEmpty) {
        final f = await _readFile(localPath);
        if (f == null) return false;
        // A fresh object name per upload, so a half-finished update can never leave a file that
        // doesn't match the key stored in its metadata row.
        storagePath = '$uid/${id}_${_token()}.enc';
        await _sb.client.storage.from(_vaultBucket).uploadBinary(
              storagePath,
              f,
              fileOptions: const FileOptions(contentType: 'application/octet-stream'),
            );
      }
      final meta = jsonEncode({
        'name': name, 'type': type, 'keymat': keymat, 'size': size, 'url': url, 'at': createdAt,
      });
      await _sb.client.from('vault_backup').upsert({
        'user_id': uid,
        'item_id': id,
        'type': type,
        'meta_enc': await _enc(utf8.encode(meta), _dk!),
        'storage_path': storagePath,
      });
      final oldPath = old?['storage_path'] as String?;
      if (oldPath != null && oldPath != storagePath) await _removeObject(oldPath);

      // Deleted while the upload was running? Then take the copy down again.
      final db = await EncryptedDb.instance();
      final now = await db.query('gallery_items', where: 'id = ?', whereArgs: [id], limit: 1);
      if (now.isNotEmpty && now.first['type'] == vaultDeleted) {
        await deleteVaultItem(id, now.first['url'] as String? ?? '');
      }
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('vault backup failed: $e');
      return false;
    } finally {
      _uploading.remove(id);
    }
  }

  /// Remove an item's server copy, leaving a marker so other devices delete it too.
  Future<bool> deleteVaultItem(String id, String urlHash) async {
    final uid = _sb.currentUser?.id;
    if (_dk == null || uid == null) return false;
    try {
      final old = await _vaultRow(uid, id);
      await _sb.client.from('vault_backup').upsert({
        'user_id': uid,
        'item_id': id,
        'type': vaultDeleted,
        'meta_enc': await _enc(utf8.encode(jsonEncode({'url': urlHash})), _dk!),
        'storage_path': null,
      });
      final path = old?['storage_path'] as String?;
      if (path != null) await _removeObject(path);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _removeObject(String path) async {
    try {
      await _sb.client.storage.from(_vaultBucket).remove([path]);
    } catch (_) {}
  }

  // ───────────────────────── seed ─────────────────────────

  /// Upload locally readable messages the server backup doesn't have yet (used when a backup
  /// identity is created for an existing, in-use account).
  Future<void> _seedFromLocal() async {
    try {
      final uid = _sb.currentUser?.id;
      if (uid == null) return;
      final have = {
        for (final r in await _allRows('message_backup', 'message_id', 'message_id', uid))
          r['message_id'] as String,
      };
      final db = await EncryptedDb.instance();
      for (final m in await db.query('msg_plain')) {
        final id = m['id'] as String;
        if (!have.contains(id)) await backupMessage(id, m['body'] as String);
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
        // The listing is paged (100 at a time), so repeat until nothing is left.
        final bucket = _sb.client.storage.from(_vaultBucket);
        for (var i = 0; i < 1000; i++) {
          final listed = await bucket.list(path: uid);
          if (listed.isEmpty) break;
          final gone = await bucket.remove([for (final e in listed) '$uid/${e.name}']);
          if (gone.isEmpty) break;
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

  Future<void> _deleteFile(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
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

/// Where the vault backup stands, for the banner on the vault screen.
class VaultSyncStatus {
  const VaultSyncStatus({
    this.running = false,
    this.locked = false,
    this.offline = false,
    this.done = 0,
    this.total = 0,
    this.failed = 0,
  });

  final bool running;
  final bool locked; // no backup key on this device: the password is needed
  final bool offline; // couldn't reach the server at all
  final int done;
  final int total;
  final int failed; // items that couldn't be copied up or down this time
}
