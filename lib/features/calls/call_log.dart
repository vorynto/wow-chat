import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/supabase/supabase_service.dart';

enum CallStatus { completed, missed, declined }

CallStatus _statusFrom(String s) => switch (s) {
      'completed' => CallStatus.completed,
      'declined' => CallStatus.declined,
      _ => CallStatus.missed,
    };

/// One call's history entry (metadata). Direction is derived per-viewer from [fromUser].
class CallLog {
  CallLog({
    required this.id,
    required this.conversationId,
    required this.fromUser,
    required this.toUser,
    required this.video,
    required this.status,
    required this.durationSec,
    required this.createdAt,
  });

  final String id;
  final String conversationId;
  final String fromUser;
  final String toUser;
  final bool video;
  final CallStatus status;
  final int durationSec;
  final DateTime createdAt;

  bool outgoingFor(String me) => fromUser == me;

  /// The other party, from [me]'s perspective.
  String peerFor(String me) => fromUser == me ? toUser : fromUser;

  factory CallLog.fromRow(Map<String, dynamic> r) => CallLog(
        id: r['id'] as String,
        conversationId: r['conversation_id'] as String,
        fromUser: r['from_user'] as String,
        toUser: r['to_user'] as String,
        video: r['video'] as bool? ?? false,
        status: _statusFrom(r['status'] as String? ?? 'missed'),
        durationSec: r['duration_sec'] as int? ?? 0,
        createdAt: DateTime.parse(r['created_at'] as String),
      );
}

/// Writes and reads the call history. The caller writes exactly one row per call when it ends;
/// both participants can read it (RLS), so each side shows its own direction/label.
class CallLogRepository {
  CallLogRepository(this._supabase);
  final SupabaseService _supabase;

  Future<void> log({
    required String conversationId,
    required String toUser,
    required bool video,
    required CallStatus status,
    required int durationSec,
  }) async {
    final me = _supabase.currentUser?.id;
    final tenantId = await _supabase.currentTenantId();
    if (me == null || tenantId == null) return;
    await _supabase.client.from('call_logs').insert({
      'tenant_id': tenantId,
      'conversation_id': conversationId,
      'from_user': me,
      'to_user': toUser,
      'video': video,
      'status': status.name,
      'duration_sec': durationSec,
    });
  }

  /// Live call history for one conversation (oldest first), for the inline chat timeline.
  Stream<List<CallLog>> watchForConversation(String conversationId) {
    return _supabase.client
        .from('call_logs')
        .stream(primaryKey: ['id'])
        .eq('conversation_id', conversationId)
        .order('created_at', ascending: true)
        .map((rows) => rows.map(CallLog.fromRow).toList());
  }

  /// The signed-in user's whole call history (newest first), for the Calls tab. RLS already
  /// limits rows to calls they took part in.
  Future<List<CallLog>> listMine() async {
    final rows = await _supabase.client
        .from('call_logs')
        .select()
        .order('created_at', ascending: false)
        .limit(200);
    return (rows as List).map((r) => CallLog.fromRow(r as Map<String, dynamic>)).toList();
  }
}
