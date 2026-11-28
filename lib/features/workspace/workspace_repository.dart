import 'dart:math';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/supabase/supabase_service.dart';

class Workspace {
  Workspace({required this.id, required this.slug, required this.name});
  final String id;
  final String slug;
  final String name;
}

class Member {
  Member({required this.id, required this.handle, this.displayName, required this.isMe});
  final String id;
  final String handle;
  final String? displayName;
  final bool isMe;
}

class Invite {
  Invite({required this.code, required this.uses, this.maxUses, this.expiresAt});
  final String code;
  final int uses;
  final int? maxUses;
  final DateTime? expiresAt;
}

/// Reads the caller's workspace (tenant), its members and invites, and creates new invites.
/// All reads are tenant-scoped by RLS, so only your own workspace is ever visible.
class WorkspaceRepository {
  WorkspaceRepository(this._supabase);
  final SupabaseService _supabase;
  SupabaseClient get _db => _supabase.client;

  Future<Workspace?> current() async {
    final row = await _db.from('tenants').select('id, slug, name').maybeSingle();
    if (row == null) return null;
    return Workspace(
      id: row['id'] as String,
      slug: row['slug'] as String,
      name: row['name'] as String,
    );
  }

  Future<List<Member>> members() async {
    final me = _supabase.currentUser?.id;
    final rows = await _db.from('profiles').select('id, handle, display_name').order('created_at');
    return (rows as List)
        .map((r) => Member(
              id: r['id'] as String,
              handle: r['handle'] as String? ?? '?',
              displayName: r['display_name'] as String?,
              isMe: r['id'] == me,
            ))
        .toList();
  }

  Future<List<Invite>> invites() async {
    final rows = await _db
        .from('tenant_invites')
        .select('code, uses, max_uses, expires_at')
        .order('created_at', ascending: false);
    return (rows as List)
        .map((r) => Invite(
              code: r['code'] as String,
              uses: r['uses'] as int? ?? 0,
              maxUses: r['max_uses'] as int?,
              expiresAt: r['expires_at'] == null ? null : DateTime.parse(r['expires_at'] as String),
            ))
        .toList();
  }

  /// Create an invite. If [code] is empty a short random one is generated. Returns the code.
  Future<String> createInvite({String code = '', int? maxUses, Duration? expiresIn}) async {
    final c = code.trim().isEmpty ? _randomCode() : code.trim().toUpperCase();
    await _db.rpc('create_invite', params: {
      'p_code': c,
      'p_max_uses': maxUses,
      'p_expires_at': expiresIn == null ? null : DateTime.now().toUtc().add(expiresIn).toIso8601String(),
    });
    return c;
  }

  String _randomCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no ambiguous chars
    final r = Random.secure();
    return List.generate(7, (_) => chars[r.nextInt(chars.length)]).join();
  }
}
