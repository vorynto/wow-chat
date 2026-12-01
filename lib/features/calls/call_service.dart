import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/config/app_config.dart';
import '../../core/config/device_id.dart';
import '../../core/crypto/crypto_engine.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../core/storage/app_lock.dart';
import '../../core/supabase/supabase_service.dart';
import 'call_foreground.dart';
import 'call_log.dart';

enum CallState { idle, calling, ringing, connected, ended }

/// One-to-one encrypted audio/video calling.
///
/// Media travels peer-to-peer over WebRTC (DTLS-SRTP encrypted). The signaling (SDP/ICE) is
/// additionally end-to-end encrypted with the same Signal session used for chat and relayed
/// through the `call_signals` table on Supabase. The server sees only ciphertext.
class CallService {
  CallService(this._supabase);
  final SupabaseService _supabase;
  final _crypto = CryptoEngine.instance;

  final state = ValueNotifier<CallState>(CallState.idle);
  final localRenderer = RTCVideoRenderer();
  final remoteRenderer = RTCVideoRenderer();
  final muted = ValueNotifier<bool>(false);
  // Audio route: false = earpiece (default for voice), true = loudspeaker.
  final speakerOn = ValueNotifier<bool>(false);

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  StreamSubscription? _signalSub;
  final _handled = <String>{};

  // Current peer.
  String? _peerUserId;
  String? _peerDeviceId;
  String? _conversationId;
  bool _video = true;

  /// Whether the active call is video (vs voice) — drives the call UI.
  bool get isVideo => _video;
  String? get peerUserId => _peerUserId;

  // Call-history bookkeeping (the caller writes one row when the call ends).
  late final CallLogRepository _logRepo = CallLogRepository(_supabase);
  bool _outgoing = false;
  DateTime? _connectedAt;
  bool _remoteDeclined = false;
  bool _logged = false;

  bool _inited = false;
  Future<void> init() async {
    if (_inited) return;
    _inited = true;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _listenForSignals();
    // "End" tapped on the ongoing call notification -> hang up.
    FlutterForegroundTask.addTaskDataCallback(_onForegroundData);
  }

  void _onForegroundData(Object data) {
    if (data == 'end_call') hangup();
  }

  Map<String, dynamic> get _config => {
        'iceServers': AppConfig.iceServers.isEmpty
            ? [
                {'urls': 'stun:stun.l.google.com:19302'}
              ]
            : (jsonDecode(AppConfig.iceServers) as List),
        'sdpSemantics': 'unified-plan',
      };

  // ───────────────────────── outgoing call ─────────────────────────
  Future<void> startCall({
    required String conversationId,
    required String peerUserId,
    required String peerDeviceId,
    bool video = true,
  }) async {
    _conversationId = conversationId;
    _peerUserId = peerUserId;
    _peerDeviceId = peerDeviceId;
    _video = video;
    _outgoing = true;
    _connectedAt = null;
    _remoteDeclined = false;
    _logged = false;
    muted.value = false;
    speakerOn.value = video; // video → loudspeaker; voice → earpiece
    AppLockService.instance.callActive = true;
    state.value = CallState.calling;

    await _crypto.ensureReady(_supabase);
    await _createPeer();

    final offer = await _pc!.createOffer();
    await _pc!.setLocalDescription(offer);
    // Carry the voice/video choice so the callee opens the matching UI and camera.
    await _send('offer', jsonEncode({'sdp': offer.sdp, 'type': offer.type, 'video': _video}));
  }

  // ───────────────────────── incoming call accept ─────────────────────────
  Future<void> _onOffer(Map<String, dynamic> data) async {
    await _createPeer();
    await _pc!.setRemoteDescription(RTCSessionDescription(data['sdp'], data['type']));
    final answer = await _pc!.createAnswer();
    await _pc!.setLocalDescription(answer);
    await _send('answer', jsonEncode({'sdp': answer.sdp, 'type': answer.type}));
    _connectedAt = DateTime.now();
    await _applyAudioRoute();
    state.value = CallState.connected;
  }

  Future<void> _createPeer() async {
    _pc = await createPeerConnection(_config);

    _localStream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': _video ? {'facingMode': 'user'} : false,
    });
    localRenderer.srcObject = _localStream;
    for (final track in _localStream!.getTracks()) {
      await _pc!.addTrack(track, _localStream!);
    }

    // Start the foreground service AFTER mic/camera are acquired — Android 14 only allows a
    // microphone/camera foreground service once those permissions are granted and in use. This
    // keeps the call (and its mic/camera) alive when the app is backgrounded or the phone locks.
    await CallForeground.start(video: _video);

    _pc!.onIceCandidate = (c) {
      if (c.candidate == null) return;
      _send('ice', jsonEncode({
        'candidate': c.candidate,
        'sdpMid': c.sdpMid,
        'sdpMLineIndex': c.sdpMLineIndex,
      }));
    };
    _pc!.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams[0];
        state.value = CallState.connected;
      }
    };
    _pc!.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
          s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        hangup(local: false);
      }
    };
  }

  // ───────────────────────── signaling I/O ─────────────────────────
  Future<void> _send(String kind, String payloadPlaintext) async {
    final me = _supabase.currentUser!.id;
    final tenantId = await _supabase.currentTenantId();
    final myDevice = await DeviceId.get();
    final address = await _crypto.sessions.ensureSession(_peerUserId!, _peerDeviceId!);
    final env = await _crypto.e2e.encryptText(address, payloadPlaintext);

    await _supabase.client.from('call_signals').insert({
      'tenant_id': tenantId,
      'conversation_id': _conversationId,
      'from_user': me,
      'to_user': _peerUserId,
      'kind': kind,
      // sender device id is non-secret (random per install) and needed to pick the session.
      'payload_enc': jsonEncode({'dev': myDevice, 'env': env}),
    });
  }

  void _listenForSignals() {
    final me = _supabase.currentUser?.id;
    if (me == null) return;
    _signalSub = _supabase.client
        .from('call_signals')
        .stream(primaryKey: ['id'])
        .eq('to_user', me)
        .order('created_at')
        .listen((rows) async {
          for (final r in rows) {
            final id = r['id'] as String;
            if (_handled.contains(id)) continue;
            _handled.add(id);
            await _handleSignal(r);
          }
        });
  }

  Future<void> _handleSignal(Map<String, dynamic> r) async {
    await _crypto.ensureReady(_supabase);
    final fromUser = r['from_user'] as String;
    final kind = r['kind'] as String;
    final wrap = jsonDecode(r['payload_enc'] as String) as Map<String, dynamic>;
    final fromDevice = wrap['dev'] as String;

    // On receive we don't build a session from a bundle: decryptText establishes it from a
    // PreKey message, or uses the existing session for whisper messages (answer/ice).
    final address = _crypto.sessions.addressFor(fromUser, fromDevice);
    final plaintext = await _crypto.e2e.decryptText(address, wrap['env'] as String);
    final data = jsonDecode(plaintext) as Map<String, dynamic>;

    switch (kind) {
      case 'offer':
        _conversationId = r['conversation_id'] as String;
        _peerUserId = fromUser;
        _peerDeviceId = fromDevice;
        _outgoing = false;
        _connectedAt = null;
        _remoteDeclined = false;
        _logged = false;
        // Match the caller's choice (voice vs video) so we don't turn on the camera for a
        // voice call. Defaults to voice if the field is absent.
        _video = data['video'] == true;
        muted.value = false;
        speakerOn.value = _video;
        AppLockService.instance.callActive = true;
        state.value = CallState.ringing;
        // Auto-answer is not done here; the UI calls acceptIncoming() which runs _onOffer.
        _pendingOffer = data;
        break;
      case 'answer':
        await _pc?.setRemoteDescription(RTCSessionDescription(data['sdp'], data['type']));
        _connectedAt = DateTime.now();
        await _applyAudioRoute();
        state.value = CallState.connected;
        break;
      case 'ice':
        await _pc?.addCandidate(RTCIceCandidate(
          data['candidate'], data['sdpMid'], data['sdpMLineIndex']));
        break;
      case 'hangup':
        // Peer hung up before we connected => they declined our call.
        if (_connectedAt == null) _remoteDeclined = true;
        await hangup(local: false);
        break;
    }
  }

  Map<String, dynamic>? _pendingOffer;

  /// UI calls this to answer a ringing call. The voice/video mode was already set from the
  /// incoming offer, so we honour that rather than forcing video on.
  Future<void> acceptIncoming() async {
    if (_pendingOffer != null) {
      await _onOffer(_pendingOffer!);
      _pendingOffer = null;
    }
  }

  // ───────────────────────── controls ─────────────────────────
  Future<void> toggleMute() async {
    final audio = _localStream?.getAudioTracks();
    if (audio != null && audio.isNotEmpty) {
      final next = !audio.first.enabled;
      audio.first.enabled = next;
      muted.value = !next;
    }
  }

  /// Toggle loudspeaker vs earpiece (voice calls default to earpiece).
  Future<void> setSpeaker(bool on) async {
    speakerOn.value = on;
    try {
      await Helper.setSpeakerphoneOn(on);
    } catch (_) {}
  }

  Future<void> _applyAudioRoute() async {
    try {
      await Helper.setSpeakerphoneOn(speakerOn.value);
    } catch (_) {}
  }

  Future<void> switchCamera() async {
    final video = _localStream?.getVideoTracks();
    if (video != null && video.isNotEmpty) {
      await Helper.switchCamera(video.first);
    }
  }

  Future<void> hangup({bool local = true}) async {
    if (local && _peerUserId != null) {
      try {
        await _send('hangup', '{}');
      } catch (_) {}
    }
    AppLockService.instance.callActive = false;
    await CallForeground.stop();
    await _writeCallLog();
    await _localStream?.dispose();
    await _pc?.close();
    _pc = null;
    _localStream = null;
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    state.value = CallState.ended;
  }

  /// The caller records one history row per call when it ends. The callee reads the same row
  /// (RLS) and renders it from its own side, so we never double-log.
  Future<void> _writeCallLog() async {
    if (_logged || !_outgoing) return;
    final peer = _peerUserId;
    final conv = _conversationId;
    if (peer == null || conv == null) return;
    _logged = true;

    final CallStatus status;
    int duration = 0;
    if (_connectedAt != null) {
      status = CallStatus.completed;
      duration = DateTime.now().difference(_connectedAt!).inSeconds;
    } else if (_remoteDeclined) {
      status = CallStatus.declined;
    } else {
      status = CallStatus.missed; // no answer / cancelled
    }
    try {
      await _logRepo.log(
        conversationId: conv,
        toUser: peer,
        video: _video,
        status: status,
        durationSec: duration,
      );
    } catch (_) {
      // History is best-effort; never let it break ending a call.
    }
  }

  Future<void> dispose() async {
    FlutterForegroundTask.removeTaskDataCallback(_onForegroundData);
    await CallForeground.stop();
    await _signalSub?.cancel();
    await _localStream?.dispose();
    await _pc?.close();
    await localRenderer.dispose();
    await remoteRenderer.dispose();
  }
}
