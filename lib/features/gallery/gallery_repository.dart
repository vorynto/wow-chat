import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../core/backup/backup_service.dart';
import '../../core/crypto/e2e_service.dart';
import '../../core/storage/encrypted_db.dart';

class GalleryItem {
  GalleryItem({
    required this.id,
    required this.name,
    required this.type, // 'image' | 'video' | 'document' | 'link'
    required this.size,
    required this.createdAt,
    required this.path,
    required this.keymat,
    this.url,
  });
  final String id;
  final String name;
  final String type;
  final int size;
  final DateTime createdAt;
  final String path;
  final String keymat;
  final String? url; // for 'link' items

  bool get isVideo => type == 'video';
  bool get isImage => type == 'image';
  bool get isDocument => type == 'document';
  bool get isLink => type == 'link';

  factory GalleryItem.fromRow(Map<String, Object?> r) => GalleryItem(
        id: r['id'] as String,
        name: r['name'] as String,
        type: r['type'] as String,
        size: r['size'] as int? ?? 0,
        createdAt: DateTime.tryParse(r['created_at'] as String? ?? '') ?? DateTime.now(),
        path: r['path'] as String? ?? '',
        keymat: r['keymat'] as String? ?? '',
        url: r['url'] as String?,
      );
}

/// A local, encrypted hidden gallery. Imported photos/videos are encrypted client-side and
/// stored as ciphertext in app-private storage; keys live in the encrypted SQLCipher DB.
/// Only ciphertext is backed up (see [BackupService]). Decryption happens on demand, in memory for images.
class GalleryRepository {
  final Map<String, Uint8List> _memCache = {};

  static const _imageExts = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'bmp'};
  static const _videoExts = {'mp4', 'mov', 'mkv', 'webm', 'avi', '3gp', 'm4v'};

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/gallery');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  String _typeFor(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (_videoExts.contains(ext)) return 'video';
    if (_imageExts.contains(ext)) return 'image';
    return 'image'; // default to image rendering
  }

  /// Import a file from disk: encrypt its bytes, store ciphertext + metadata.
  Future<void> importFile({required String sourcePath, required String name}) async {
    await importBytes(name: name, bytes: await File(sourcePath).readAsBytes());
  }

  /// Import raw bytes (e.g. from a device asset): encrypt, store ciphertext + metadata.
  /// Pass [id] to make the import idempotent (e.g. a chat message's id), so the same media is
  /// never saved to the vault twice.
  Future<void> importBytes({
    required String name,
    required Uint8List bytes,
    String? type,
    String? id,
  }) async {
    final itemId = id ?? DateTime.now().microsecondsSinceEpoch.toString();
    final db = await EncryptedDb.instance();
    if (id != null) {
      final existing = await db.query('gallery_items', where: 'id = ?', whereArgs: [itemId], limit: 1);
      if (existing.isNotEmpty) return;
    }

    final (cipher, keymat) = await E2EService.encryptMedia(bytes);
    final dir = await _dir();
    final outPath = '${dir.path}/$itemId.enc';
    await File(outPath).writeAsBytes(cipher, flush: true);

    final itemType = type ?? _typeFor(name);
    final createdAt = DateTime.now().toIso8601String();
    await db.insert('gallery_items', {
      'id': itemId,
      'path': outPath,
      'name': name,
      'type': itemType,
      'keymat': keymat,
      'size': bytes.length,
      'created_at': createdAt,
      'url': null,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    // Encrypted cloud backup so the item survives a reinstall.
    BackupService.instance.backupVaultItem(
      id: itemId, name: name, type: itemType, keymat: keymat, size: bytes.length,
      localPath: outPath, createdAt: createdAt);
  }

  /// Document MIME → vault type.
  static String typeForMime(String mime) {
    if (mime.startsWith('image/')) return 'image';
    if (mime.startsWith('video/')) return 'video';
    return 'document';
  }

  /// Save a shared link into the vault (deduped by URL). An optional [thumb] (preview image
  /// bytes) is encrypted and stored just like media, and [title] becomes the display name.
  Future<void> addLink(String url, {String? sourceId, String? title, Uint8List? thumb}) async {
    final clean = url.trim();
    if (clean.isEmpty) return;
    final db = await EncryptedDb.instance();
    // Already saved, or deleted by the user (deleted links are remembered by hash only).
    final dup = await db.query('gallery_items',
        where: 'url = ? OR url = ? OR id = ?',
        whereArgs: [clean, await _urlHash(clean), sourceId ?? ''],
        limit: 1);
    if (dup.isNotEmpty) return;
    final id = sourceId ?? 'link_${DateTime.now().microsecondsSinceEpoch}';

    var path = '';
    var keymat = '';
    var size = 0;
    if (thumb != null && thumb.isNotEmpty) {
      final (cipher, k) = await E2EService.encryptMedia(thumb);
      final dir = await _dir();
      path = '${dir.path}/$id.enc';
      await File(path).writeAsBytes(cipher, flush: true);
      keymat = k;
      size = thumb.length;
    }

    final createdAt = DateTime.now().toIso8601String();
    final linkName = (title == null || title.isEmpty) ? clean : title;
    await db.insert('gallery_items', {
      'id': id,
      'path': path,
      'name': linkName,
      'type': 'link',
      'keymat': keymat,
      'size': size,
      'created_at': createdAt,
      'url': clean,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    BackupService.instance.backupVaultItem(
      id: id, name: linkName, type: 'link', keymat: keymat, size: size, url: clean,
      localPath: path.isEmpty ? null : path, createdAt: createdAt);
  }

  Future<List<GalleryItem>> list({String? type}) async {
    final db = await EncryptedDb.instance();
    final rows = type == null
        ? await db.query('gallery_items',
            where: 'type != ?',
            whereArgs: [BackupService.vaultDeleted],
            orderBy: 'created_at DESC')
        : await db.query('gallery_items',
            where: 'type = ?', whereArgs: [type], orderBy: 'created_at DESC');
    return rows.map(GalleryItem.fromRow).toList();
  }

  /// Decrypt an item's bytes into memory (cached for the session).
  Future<Uint8List> bytes(GalleryItem item) async {
    final cached = _memCache[item.id];
    if (cached != null) return cached;
    final cipher = await File(item.path).readAsBytes();
    final plain = await E2EService.decryptMedia(cipher, item.keymat);
    final out = Uint8List.fromList(plain);
    _memCache[item.id] = out;
    return out;
  }

  /// Decrypt a video to a temporary file for playback; caller deletes it when done.
  Future<String> decryptToTemp(GalleryItem item) async {
    final tmp = await getTemporaryDirectory();
    final out = File('${tmp.path}/${item.id}_${item.name}');
    await out.writeAsBytes(await bytes(item), flush: true);
    return out.path;
  }

  static Future<String> _urlHash(String url) async =>
      'sha256:${base64.encode((await Sha256().hash(utf8.encode(url))).bytes)}';

  /// Delete an item here and from the backup. A contentless marker row stays behind, otherwise
  /// the next sync (or reopening the chat it came from) would put the item straight back.
  Future<void> delete(GalleryItem item) async {
    final db = await EncryptedDb.instance();
    final url = item.url ?? '';
    final hash = url.isEmpty ? '' : await _urlHash(url);
    await db.insert('gallery_items', BackupService.vaultTombstone(item.id, hash),
        conflictAlgorithm: ConflictAlgorithm.replace);
    _memCache.remove(item.id);
    if (item.path.isNotEmpty) {
      try {
        await File(item.path).delete();
      } catch (_) {}
    }
    unawaited(BackupService.instance.deleteVaultItem(item.id, hash));
  }
}
