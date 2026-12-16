import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../core/supabase/supabase_service.dart';

/// Reads and writes profile pictures. A picture is a small (≤640px) PNG stored as base64 on
/// the user's `profiles` row, so same-tenant contacts can see it (profiles_read RLS) without a
/// separate storage bucket. Own-avatar changes go through the `set_avatar` SECURITY DEFINER
/// RPC so they work regardless of the active workspace.
class ProfileRepository {
  ProfileRepository(this._supabase);
  final SupabaseService _supabase;

  // userId -> base64 PNG (or '' when the user has no avatar). Bumped by [avatarRev] so widgets
  // showing an avatar can rebuild after a change.
  static final _cache = <String, String>{};
  static final avatarRev = ValueNotifier<int>(0);

  String? get _uid => _supabase.currentUser?.id;

  /// Downscale picked image bytes to a square-ish PNG no wider than [maxW] using only dart:ui
  /// (no extra dependency), returning the base64 string ready to store. 640px keeps the full-
  /// screen "tap to expand" view crisp while staying small enough to inline on the profiles row.
  static Future<String> encodeAvatar(Uint8List raw, {int maxW = 640}) async {
    final codec = await ui.instantiateImageCodec(raw, targetWidth: maxW);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    return base64.encode(data!.buffer.asUint8List());
  }

  /// Decode a stored base64 avatar back to bytes (null/empty -> null).
  static Uint8List? decode(String? b64) {
    if (b64 == null || b64.isEmpty) return null;
    try {
      return base64.decode(b64);
    } catch (_) {
      return null;
    }
  }

  Future<void> setMyAvatar(Uint8List rawImageBytes) async {
    final b64 = await encodeAvatar(rawImageBytes);
    await _supabase.client.rpc('set_avatar', params: {'p_b64': b64});
    final uid = _uid;
    if (uid != null) _cache[uid] = b64;
    avatarRev.value++;
  }

  Future<void> removeMyAvatar() async {
    await _supabase.client.rpc('set_avatar', params: {'p_b64': null});
    final uid = _uid;
    if (uid != null) _cache[uid] = '';
    avatarRev.value++;
  }

  /// Base64 avatar for [userId] ('' when none). Cached in memory for the session.
  Future<String> avatarFor(String userId) async {
    if (userId.isEmpty) return '';
    final hit = _cache[userId];
    if (hit != null) return hit;
    try {
      final row = await _supabase.client
          .from('profiles')
          .select('avatar_b64')
          .eq('id', userId)
          .maybeSingle();
      final b64 = (row?['avatar_b64'] as String?) ?? '';
      _cache[userId] = b64;
      return b64;
    } catch (_) {
      return '';
    }
  }

  Future<String> myAvatar() async {
    final uid = _uid;
    if (uid == null) return '';
    return avatarFor(uid);
  }
}
