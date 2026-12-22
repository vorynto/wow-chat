import 'dart:convert';
import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/backup/backup_service.dart';
import '../../core/config/device_id.dart';
import '../../core/crypto/crypto_engine.dart';
import '../../core/crypto/e2e_service.dart';
import '../../core/supabase/supabase_service.dart';
import 'link_preview_service.dart';
import 'local_message_cache.dart';
import 'message_content.dart';
import 'models.dart';

/// Sends and receives end-to-end encrypted messages.
///
/// For a 1:1 conversation we encrypt per-recipient-device with the Double Ratchet. (Group
/// conversations will use Signal sender keys — a later step; this class currently targets 1:1.)
class ChatRepository {
  ChatRepository(this._supabase);
  final SupabaseService _supabase;

  SupabaseClient get _db => _supabase.client;
  final _crypto = CryptoEngine.instance;

  /// Decrypted message plaintext (sent + received), persisted in the encrypted local DB.
  final _cache = LocalMessageCache();

  Future<void> _ensureCrypto() => _crypto.ensureReady(_supabase);

  /// Members of the ACTIVE workspace other than me, for starting a new chat. RLS (memberships)
  /// limits this to the current workspace.
  Future<List<Map<String, dynamic>>> listContacts() async {
    final me = _supabase.currentUser!.id;
    final rows = await _db.from('memberships').select('user_id, handle').neq('user_id', me);
    return (rows as List)
        .map((r) => {'id': r['user_id'], 'handle': r['handle'], 'display_name': null})
        .toList();
  }

  /// Map of userId -> handle for everyone in the active workspace (RLS-scoped).
  Future<Map<String, String>> memberHandles() async {
    final rows = await _db.from('memberships').select('user_id, handle');
    return {
      for (final r in (rows as List))
        r['user_id'] as String: (r['handle'] as String? ?? 'user'),
    };
  }

  /// The most recently registered device id for a user (1:1 targets a single device for now).
  Future<String?> primaryDeviceId(String userId) async {
    final row = await _db
        .from('device_keys')
        .select('device_id')
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(1)
        .maybeSingle();
    return row?['device_id'] as String?;
  }

  /// Every registered device of a user, newest first (capped). Used for fan-out.
  Future<List<String>> _devicesOf(String userId, {int limit = 10}) async {
    final rows = await _db
        .from('device_keys')
        .select('device_id')
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(limit);
    return [for (final r in (rows as List)) r['device_id'] as String];
  }

  /// The (userId, deviceId) pairs a message should be encrypted for: all of the recipient's
  /// devices plus all of my OWN other devices (so my other devices can read what I send),
  /// excluding the device doing the sending. [fallbackDevice] is included if lookups return
  /// nothing. De-duplicated.
  Future<List<(String, String)>> _fanoutTargets(
      String me, String otherUserId, String myDeviceId, String fallbackDevice) async {
    final targets = <(String, String)>[];
    final seen = <String>{};
    void add(String uid, String dev) {
      if (uid == me && dev == myDeviceId) return; // never encrypt to the sending device
      if (seen.add(dev)) targets.add((uid, dev));
    }
    try { for (final d in await _devicesOf(otherUserId)) add(otherUserId, d); } catch (_) {}
    try { for (final d in await _devicesOf(me)) add(me, d); } catch (_) {}
    if (targets.isEmpty && fallbackDevice.isNotEmpty) add(otherUserId, fallbackDevice);
    return targets;
  }

  /// Delete a whole conversation (members + messages cascade) — member-gated RPC.
  Future<void> deleteConversation(String conversationId) async {
    await _db.rpc('delete_conversation', params: {'p_conversation': conversationId});
  }

  /// Delete a single message you sent (RLS allows deleting your own).
  Future<void> deleteMessage(String messageId) async {
    await _db.from('messages').delete().eq('id', messageId);
  }

  /// Mark the other side's messages as delivered (double tick) — call when they arrive.
  Future<void> markDelivered(String conversationId) async {
    try {
      await _db.rpc('mark_messages_delivered', params: {'p_conversation': conversationId});
    } catch (_) {}
  }

  /// Mark the other side's messages as read (blue tick) — call while the chat is on screen,
  /// honoring the viewer's read-receipts setting.
  Future<void> markRead(String conversationId) async {
    try {
      await _db.rpc('mark_messages_read', params: {'p_conversation': conversationId});
    } catch (_) {}
  }

  /// The other participant of a 1:1 conversation (for reopening from the chat list).
  Future<({String userId, String handle, String? deviceId})?> conversationPeer(
      String conversationId) async {
    final me = _supabase.currentUser!.id;
    final rows = await _db
        .from('conversation_members')
        .select('user_id')
        .eq('conversation_id', conversationId)
        .neq('user_id', me);
    if ((rows as List).isEmpty) return null;
    final otherId = rows.first['user_id'] as String;
    final prof = await _db.from('memberships').select('handle').eq('user_id', otherId).maybeSingle();
    final device = await primaryDeviceId(otherId);
    return (userId: otherId, handle: prof?['handle'] as String? ?? 'user', deviceId: device);
  }

  /// List conversations the caller is a member of.
  Future<List<Conversation>> listConversations() async {
    final rows = await _db
        .from('conversations')
        .select('id, is_group, created_at')
        .order('created_at', ascending: false);
    return (rows as List).map((r) => Conversation.fromRow(r)).toList();
  }

  /// Open the 1:1 conversation with another member — reusing the existing one if present, so
  /// repeated chats with the same person don't create duplicates. Atomic SECURITY DEFINER RPC.
  Future<String> startDirectConversation(String otherUserId) async {
    final id = await _db.rpc('get_or_create_direct', params: {'p_other': otherUserId});
    return id as String;
  }

  /// Core send: encrypt a structured [content] envelope and insert the message.
  Future<void> _send({
    required String conversationId,
    required String otherUserId,
    required String otherDeviceId,
    required MessageContent content,
    String? mediaPath,
    int? ttlSec,
  }) async {
    await _ensureCrypto();
    final me = _supabase.currentUser!.id;
    final tenantId = await _supabase.currentTenantId();

    final body = content.encode();
    // Multi-device fan-out: encrypt a copy for EVERY registered device of the recipient and of
    // my own other devices, so each can read the message natively (no reliance on the cloud
    // backup). The envelope is a v2 map {v,s,e}: s = my device id (so the receiver knows which
    // session to use), e = { deviceId: {t,b} } with one Double-Ratchet ciphertext per device.
    final myDeviceId = await DeviceId.get();
    final targets = await _fanoutTargets(me, otherUserId, myDeviceId, otherDeviceId);
    final envMap = <String, dynamic>{};
    for (final t in targets) {
      try {
        final address = await _crypto.sessions.ensureSession(t.$1, t.$2);
        final envStr = await _crypto.e2e.encryptText(address, body);
        envMap[t.$2] = jsonDecode(envStr);
      } catch (_) {
        // A single unreachable device must not block the send to the others.
      }
    }
    if (envMap.isEmpty) {
      // Last resort: at least reach the recipient's current primary device.
      final currentDevice = await primaryDeviceId(otherUserId) ?? otherDeviceId;
      final address = await _crypto.sessions.ensureSession(otherUserId, currentDevice);
      final envStr = await _crypto.e2e.encryptText(address, body);
      envMap[currentDevice] = jsonDecode(envStr);
    }
    final envelope = jsonEncode({'v': 2, 's': myDeviceId, 'e': envMap});

    final inserted = await _db.from('messages').insert({
      'tenant_id': tenantId,
      'conversation_id': conversationId,
      'sender_id': me,
      'body_enc': envelope,
      if (mediaPath != null) 'media_path': mediaPath,
      'expires_at': ttlSec == null || ttlSec == 0
          ? null
          : DateTime.now().toUtc().add(Duration(seconds: ttlSec)).toIso8601String(),
    }).select('id').single();
    final mid = inserted['id'] as String;
    await _cache.put(mid, body);
    BackupService.instance.backupMessage(mid, body); // fire-and-forget encrypted backup
  }

  /// Send a text message (optionally quoting another message).
  Future<void> sendText({
    required String conversationId,
    required String otherUserId,
    required String otherDeviceId,
    required String text,
    ReplyRef? replyTo,
    int? ttlSec,
  }) async {
    // If the message contains a link, build a preview on our device and embed it (so the
    // recipient shows a thumbnail without fetching the URL). Best-effort — never blocks sending.
    LinkPreview? preview;
    final url = LinkPreviewService.firstUrl(text);
    if (url != null) {
      try {
        preview = await LinkPreviewService.fetch(url);
      } catch (_) {}
    }
    await _send(
      conversationId: conversationId,
      otherUserId: otherUserId,
      otherDeviceId: otherDeviceId,
      content: MessageContent(kind: 'text', text: text, replyTo: replyTo, linkPreview: preview),
      ttlSec: ttlSec,
    );
  }

  /// Send a sticker (an emoji glyph rendered large), optionally quoting another message.
  Future<void> sendSticker({
    required String conversationId,
    required String otherUserId,
    required String otherDeviceId,
    required String sticker,
    ReplyRef? replyTo,
    int? ttlSec,
  }) =>
      _send(
        conversationId: conversationId,
        otherUserId: otherUserId,
        otherDeviceId: otherDeviceId,
        content: MessageContent(kind: 'sticker', sticker: sticker, replyTo: replyTo),
        ttlSec: ttlSec,
      );

  static const _mediaBucket = 'media';

  /// Encrypt a file client-side, upload only the ciphertext to Storage, and send an E2E
  /// message carrying the filename/type and the decryption key. The server never sees the
  /// plaintext file or its key.
  Future<void> sendMedia({
    required String conversationId,
    required String otherUserId,
    required String otherDeviceId,
    required String fileName,
    required String mimeType,
    required Uint8List bytes,
    String caption = '',
    ReplyRef? replyTo,
    int? ttlSec,
    bool fromVault = false,
  }) async {
    await _ensureCrypto();
    final tenantId = await _supabase.currentTenantId();

    final (cipher, keyMaterial) = await E2EService.encryptMedia(bytes);
    final objectPath =
        '$tenantId/$conversationId/${DateTime.now().microsecondsSinceEpoch}.bin';
    await _db.storage.from(_mediaBucket).uploadBinary(
          objectPath,
          Uint8List.fromList(cipher),
          fileOptions: const FileOptions(contentType: 'application/octet-stream'),
        );

    await _send(
      conversationId: conversationId,
      otherUserId: otherUserId,
      otherDeviceId: otherDeviceId,
      mediaPath: objectPath,
      ttlSec: ttlSec,
      content: MessageContent(
        kind: 'media',
        mediaName: fileName,
        mediaType: mimeType,
        mediaKey: keyMaterial,
        caption: caption,
        replyTo: replyTo,
        fromVault: fromVault,
      ),
    );
  }

  /// Download + decrypt a media message's bytes. Cached in memory by message id so inline
  /// previews (images/GIFs) don't re-download on every stream emission.
  final Map<String, Uint8List> _mediaBytesCache = {};

  Future<Uint8List> mediaBytes(String messageId, String mediaPath, String keyMaterial) async {
    final cached = _mediaBytesCache[messageId];
    if (cached != null) return cached;
    final cipher = await _db.storage.from(_mediaBucket).download(mediaPath);
    final plain = await E2EService.decryptMedia(cipher, keyMaterial);
    final out = Uint8List.fromList(plain);
    _mediaBytesCache[messageId] = out;
    return out;
  }

  /// Live stream of messages for a conversation, decrypted locally, that heals itself.
  ///
  /// Realtime can drop or error (socket reset, auth-token refresh, a transient crypto/DB
  /// hiccup). The underlying [_watchMessagesRaw] stream would then terminate with an error and
  /// stay dead, blanking the chat. Here we transparently re-subscribe with exponential backoff
  /// and only give up — propagating the error so the UI can show a manual "Retry" — after
  /// several consecutive failures. Any successful emission resets the backoff.
  Stream<List<ChatMessage>> watchMessages({
    required String conversationId,
    required String otherUserId,
    required String otherDeviceId,
  }) async* {
    // Warm the in-memory plaintext cache once (fast, local) so the per-message reads below never
    // hit the database while streaming — this is the main chat-speed win.
    try {
      await _cache.preloadAll();
    } catch (_) {}
    // Pull any backed-up messages this device is missing (reinstall / device switch) so history
    // shows real text instead of "[sent]" / "[unable to decrypt]". Run it in the BACKGROUND so
    // opening a chat isn't blocked on a network round-trip; synced text appears on a later emit.
    // ignore: unawaited_futures
    BackupService.instance.syncMessagesFromBackup();
    var backoff = const Duration(seconds: 1);
    const maxBackoff = Duration(seconds: 20);
    var failures = 0;
    while (true) {
      try {
        await for (final v in _watchMessagesRaw(
          conversationId: conversationId,
          otherUserId: otherUserId,
          otherDeviceId: otherDeviceId,
        )) {
          failures = 0;
          backoff = const Duration(seconds: 1);
          yield v;
        }
        return; // normal completion — nothing more to stream
      } catch (_) {
        failures++;
        if (failures > 6) rethrow; // persistent failure — let the chat surface it + Retry
        await Future<void>.delayed(backoff);
        final next = backoff * 2;
        backoff = next > maxBackoff ? maxBackoff : next;
      }
    }
  }

  Stream<List<ChatMessage>> _watchMessagesRaw({
    required String conversationId,
    required String otherUserId,
    required String otherDeviceId,
  }) {
    return _db
        .from('messages')
        .stream(primaryKey: ['id'])
        .eq('conversation_id', conversationId)
        // NOTE: the realtime stream's .order() defaults to DESCENDING, which would put the
        // newest message on top. Force ascending so the latest sits at the bottom (WhatsApp).
        .order('created_at', ascending: true)
        .asyncMap((rows) async {
          await _ensureCrypto();
          final me = _supabase.currentUser!.id;
          final myDeviceId = await DeviceId.get();
          final now = DateTime.now().toUtc();

          // First pass: resolve plaintext from the local cache, else try to Double-Ratchet-
          // decrypt (once). Collect the ids we still couldn't read so we can recover them from
          // the encrypted backup in a single batched query below.
          final resolved = <String, String?>{}; // id -> plaintext (null = still unreadable)
          final rowById = <String, Map<String, dynamic>>{};
          final order = <String>[];
          final seen = <String>{};
          final failedIds = <String>[];
          for (final r in rows) {
            final id = r['id'] as String;
            if (!seen.add(id)) continue;
            // Hide disappearing messages whose TTL has passed, even if the cleanup job hasn't run.
            final exp = r['expires_at'] == null ? null : DateTime.parse(r['expires_at'] as String);
            if (exp != null && exp.toUtc().isBefore(now)) continue;
            order.add(id);
            rowById[id] = r;
            final senderId = r['sender_id'] as String;
            String? text = await _cache.get(id);
            if (text == null) {
              final raw = r['body_enc'] as String;
              Map<String, dynamic>? v2;
              try {
                final p = jsonDecode(raw);
                if (p is Map<String, dynamic> && p['v'] == 2) v2 = p;
              } catch (_) {}
              if (v2 != null) {
                // Multi-device envelope: decrypt the copy addressed to THIS device, using the
                // sender's device id carried in the envelope.
                final senderDev = v2['s'] as String?;
                final e = v2['e'];
                final mineEnv = (e is Map && e[myDeviceId] != null) ? jsonEncode(e[myDeviceId]) : null;
                final ownFromThisDevice = senderId == me && senderDev == myDeviceId;
                if (ownFromThisDevice) {
                  // My own message from this very device — plaintext lives only in my local cache.
                } else if (mineEnv != null && senderDev != null) {
                  try {
                    final address = await _crypto.sessions.ensureSession(senderId, senderDev);
                    text = await _crypto.e2e.decryptText(address, mineEnv);
                    await _cache.put(id, text);
                    BackupService.instance.backupMessage(id, text);
                  } catch (_) {
                    if (senderId != me) failedIds.add(id);
                  }
                } else if (senderId != me) {
                  failedIds.add(id); // not addressed to this device — try the backup
                }
              } else if (senderId != me) {
                // Legacy single-envelope message.
                try {
                  final address = await _crypto.sessions.ensureSession(otherUserId, otherDeviceId);
                  text = await _crypto.e2e.decryptText(address, raw);
                  await _cache.put(id, text);
                  BackupService.instance.backupMessage(id, text);
                } catch (_) {
                  failedIds.add(id);
                }
              }
            }
            resolved[id] = text;
          }

          // Recover the unreadable ones from the cloud backup (uploaded by whichever of my devices
          // could read them). One query for the whole snapshot — only when something failed.
          if (failedIds.isNotEmpty) {
            try {
              final recovered = await BackupService.instance.fetchMessages(failedIds);
              recovered.forEach((id, plain) => resolved[id] = plain);
            } catch (_) {}
          }

          // Second pass: build the messages in order.
          final out = <ChatMessage>[];
          for (final id in order) {
            try {
              final r = rowById[id]!;
              final senderId = r['sender_id'] as String;
              final text = resolved[id];
              final content = text == null ? null : MessageContent.parse(text);
              out.add(ChatMessage(
                id: id,
                conversationId: conversationId,
                senderId: senderId,
                createdAt: DateTime.parse(r['created_at'] as String),
                text: content?.text,
                content: content,
                mediaPath: r['media_path'] as String?,
                expiresAt: r['expires_at'] == null ? null : DateTime.parse(r['expires_at'] as String),
                decryptFailed: text == null && senderId != me,
                deliveredAt: r['delivered_at'] == null ? null : DateTime.parse(r['delivered_at'] as String),
                readAt: r['read_at'] == null ? null : DateTime.parse(r['read_at'] as String),
              ));
            } catch (_) {
              // A single malformed row must never take down the whole conversation.
              continue;
            }
          }
          return out;
        });
  }
}
