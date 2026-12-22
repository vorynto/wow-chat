import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/config/app_config.dart';
import '../../core/config/device_id.dart';
import '../../core/crypto/crypto_engine.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../core/storage/app_lock.dart';
import '../../core/supabase/supabase_service.dart';
import '../../core/util/async_lock.dart';
import 'call_foreground.dart';
import 'call_log.dart';

enum CallState { idle, calling, ringing, connecting, connected, ended }

/// One-to-one encrypted audio/video calling.
///
/// Media travels peer-to-peer over WebRTC (DTLS-SRTP encrypted). The signaling (SDP/ICE) is
/// additionally end-to-end encrypted with the same Signal session used for chat and relayed
/// through the `call_signals` table on Supabase. The server sees only ciphertext.
///
/// Signal kinds: `offer` (also re-sent mid-call with `restart` to recover a dropped connection),
/// `answer`, `ice` (a batch of candidates), `hangup`. Every payload carries the call id `c`, so
/// leftovers from an earlier call are ignored. An offer goes to all of the peer's devices; once
/// one answers, everything else goes to that device only.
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
  /// The connection dropped mid-call and we're trying to get it back.
  final reconnecting = ValueNotifier<bool>(false);
  /// Whether the peer's video track has arrived.
  final remoteVideo = ValueNotifier<bool>(false);
  /// Why the last call ended, when that's worth telling the user (null for a normal hang-up).
  String? endReason;

  static const _ringTimeout = Duration(seconds: 45);
  static const _connectTimeout = Duration(seconds: 30);
  static const _reconnectTimeout = Duration(seconds: 25);
  static const _staleSignal = Duration(seconds: 90);

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  StreamSubscription? _signalSub;
  Timer? _resubscribe;
  final _handled = <String>{};
  bool _firstSnapshot = true;

  // Signals are handled, and sent, strictly in order: a candidate must not overtake its offer.
  final _inbox = AsyncLock();
  final _outbox = AsyncLock();

  // Current call.
  String _callId = '';
  String? _peerUserId;
  String? _peerDeviceId; // the device we're in the call with; null until one has answered
  String? _conversationId;
  bool _video = true;
  bool _outgoing = false;
  Map<String, dynamic>? _pendingOffer;

  // ICE candidates that can't be used yet: theirs until we've set their description, ours until
  // our offer has been answered / our answer has been sent.
  final _remoteIce = <RTCIceCandidate>[];
  final _localIce = <Map<String, dynamic>>[];
  bool _remoteReady = false;
  bool _canSendIce = false;
  Timer? _iceFlush;

  Timer? _deadline; // ringing, connecting or reconnecting has taken too long
  Timer? _restart;

  /// Whether the active call is video (vs voice) — drives the call UI.
  bool get isVideo => _video;
  String? get peerUserId => _peerUserId;
  bool get isBusy => switch (state.value) {
        CallState.idle || CallState.ended => false,
        _ => true,
      };

  // Call-history bookkeeping (the caller writes one row when the call ends).
  late final CallLogRepository _logRepo = CallLogRepository(_supabase);
  DateTime? _connectedAt;
  bool _answered = false;
  bool _remoteDeclined = false;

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
                {
                  'urls': [
                    'stun:stun.l.google.com:19302',
                    'stun:stun1.l.google.com:19302',
                    'stun:stun.cloudflare.com:3478',
                  ]
                }
              ]
            : (jsonDecode(AppConfig.iceServers) as List),
        'sdpSemantics': 'unified-plan',
        'bundlePolicy': 'max-bundle',
        'rtcpMuxPolicy': 'require',
        // Keep looking for new network paths, so a Wi-Fi <-> mobile data switch can recover.
        'continualGatheringPolicy': 'gather_continually',
      };

  void _begin({
    required String callId,
    required String conversationId,
    required String peerUserId,
    required String? peerDeviceId,
    required bool video,
    required bool outgoing,
  }) {
    _callId = callId;
    _conversationId = conversationId;
    _peerUserId = peerUserId;
    _peerDeviceId = peerDeviceId;
    _video = video;
    _outgoing = outgoing;
    _pendingOffer = null;
    _connectedAt = null;
    _answered = false;
    _remoteDeclined = false;
    _remoteReady = false;
    _canSendIce = false;
    _remoteIce.clear();
    _localIce.clear();
    endReason = null;
    muted.value = false;
    reconnecting.value = false;
    remoteVideo.value = false;
    speakerOn.value = video; // video → loudspeaker; voice → earpiece
    AppLockService.instance.callActive = true;
  }

  /// Whether [id] is still the call in progress. Checked after every await: the user or the peer
  /// can hang up while we're waiting for the camera or the network.
  bool _live(String id) => id == _callId && isBusy;

  void _setDeadline(Duration after, void Function() onExpired) {
    _deadline?.cancel();
    _deadline = Timer(after, onExpired);
  }

  Future<void> _fail(String reason) async {
    if (!isBusy) return;
    endReason = reason;
    await hangup();
  }

  // ───────────────────────── outgoing call ─────────────────────────
  Future<void> startCall({
    required String conversationId,
    required String peerUserId,
    required String peerDeviceId,
    bool video = true,
  }) async {
    if (isBusy) return;
    final id = _newCallId();
    _begin(
      callId: id,
      conversationId: conversationId,
      peerUserId: peerUserId,
      peerDeviceId: null,
      video: video,
      outgoing: true,
    );
    state.value = CallState.calling;
    try {
      await _crypto.ensureReady(_supabase);
      if (!_live(id) || !await _createPeer(id)) return;
      final offer = await _pc!.createOffer();
      if (!_live(id)) return;
      final sdp = _tuneOpus(offer.sdp!);
      await _pc!.setLocalDescription(RTCSessionDescription(sdp, offer.type));
      if (!_live(id)) return;
      // Carry the voice/video choice so the callee opens the matching UI and camera.
      await _post('offer', {'sdp': sdp, 'type': offer.type, 'video': _video},
          fallbackDevice: peerDeviceId);
      if (!_live(id) || state.value != CallState.calling) return;
      _setDeadline(_ringTimeout, () => _fail('No answer'));
    } catch (e) {
      if (_live(id)) await _fail(_describe(e));
    }
  }

  static String _newCallId() {
    final r = Random.secure();
    return base64Url.encode(List.generate(12, (_) => r.nextInt(256)));
  }

  static String _describe(Object e) {
    final s = '$e';
    if (s.contains('NotAllowed') || s.toLowerCase().contains('permission')) {
      return 'Allow microphone and camera access to make calls.';
    }
    return 'Call failed: $s';
  }

  // ───────────────────────── incoming call accept ─────────────────────────

  /// UI calls this to answer a ringing call. The voice/video mode was already set from the
  /// incoming offer, so we honour that rather than forcing video on.
  Future<void> acceptIncoming() async {
    final offer = _pendingOffer;
    if (offer == null || state.value != CallState.ringing) return;
    _pendingOffer = null;
    final id = _callId;
    _answered = true;
    state.value = CallState.connecting;
    _setDeadline(_connectTimeout, _couldNotConnect);
    try {
      if (!await _createPeer(id)) return;
      await _answer(id, offer);
      await _applyAudioRoute();
    } catch (e) {
      if (_live(id)) await _fail(_describe(e));
    }
  }

  /// Apply an offer (first or restart) and reply with our answer.
  Future<void> _answer(String id, Map<String, dynamic> offer) async {
    final pc = _pc!;
    _canSendIce = false;
    await pc.setRemoteDescription(RTCSessionDescription(offer['sdp'], offer['type']));
    if (!_live(id)) return;
    await _drainRemoteIce();
    final answer = await pc.createAnswer();
    if (!_live(id)) return;
    final sdp = _tuneOpus(answer.sdp!);
    await pc.setLocalDescription(RTCSessionDescription(sdp, answer.type));
    if (!_live(id)) return;
    await _post('answer', {'sdp': sdp, 'type': answer.type});
    _allowLocalIce();
  }

  void _couldNotConnect() => _fail(
      'Couldn’t connect. One of the networks is blocking direct calls — try another Wi-Fi or mobile data.');

  /// Get the microphone/camera and build the peer connection. Returns false if the call was
  /// ended meanwhile (everything acquired is released again).
  Future<bool> _createPeer(String id) async {
    MediaStream stream;
    var haveCamera = _video;
    try {
      // `audio: true` turns on the plugin's echo cancellation, noise suppression and automatic
      // gain; passing a constraints map instead would switch those defaults off.
      stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': _video
            ? {'facingMode': 'user', 'width': 1280, 'height': 720, 'frameRate': 30}
            : false,
      });
    } catch (_) {
      if (!_video) rethrow;
      // No usable camera: still take part with sound, and still see the other side.
      stream = await navigator.mediaDevices.getUserMedia({'audio': true, 'video': false});
      haveCamera = false;
    }
    if (!_live(id)) {
      await _release(stream, null);
      return false;
    }
    final pc = await createPeerConnection(_config);
    if (!_live(id)) {
      await _release(stream, pc);
      return false;
    }
    _localStream = stream;
    _pc = pc;

    pc.onIceCandidate = (c) {
      if (_pc != pc || (c.candidate ?? '').isEmpty) return;
      _localIce.add({
        'candidate': c.candidate,
        'sdpMid': c.sdpMid,
        'sdpMLineIndex': c.sdpMLineIndex,
      });
      _scheduleIceFlush();
    };
    pc.onTrack = (event) {
      if (_pc != pc || event.streams.isEmpty) return;
      // Fires once per track. Attach again for the video track: if only the audio had arrived
      // the first time, the renderer found no picture to show and won't look again by itself.
      if (event.track.kind == 'video' || remoteRenderer.srcObject == null) {
        remoteRenderer.srcObject = event.streams[0];
      }
      if (event.track.kind == 'video') remoteVideo.value = true;
    };
    pc.onConnectionState = (s) {
      if (_pc == pc) _onConnectionState(s);
    };

    if (haveCamera) localRenderer.srcObject = stream;
    for (final track in stream.getTracks()) {
      await pc.addTrack(track, stream);
    }
    if (_video && !haveCamera && _outgoing) {
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
    }

    // Start the foreground service AFTER mic/camera are acquired — Android 14 only allows a
    // microphone/camera foreground service once those permissions are granted and in use. This
    // keeps the call (and its mic/camera) alive when the app is backgrounded or the phone locks.
    // Not awaited: it may show a notification prompt, which mustn't hold up connecting.
    unawaited(CallForeground.start(video: haveCamera).then((_) {
      if (!isBusy) CallForeground.stop();
    }));
    return _live(id);
  }

  static Future<void> _release(MediaStream? stream, RTCPeerConnection? pc) async {
    try {
      for (final t in stream?.getTracks() ?? const <MediaStreamTrack>[]) {
        await t.stop();
      }
      await stream?.dispose();
    } catch (_) {}
    try {
      await pc?.close();
    } catch (_) {}
  }

  // ───────────────────────── connection health ─────────────────────────

  void _onConnectionState(RTCPeerConnectionState s) {
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        _deadline?.cancel();
        _restart?.cancel();
        reconnecting.value = false;
        _connectedAt ??= DateTime.now();
        state.value = CallState.connected;
        _applyAudioRoute();
        _tuneSenders();
        break;
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        // Usually a brief dip that heals by itself; only step in if it lasts.
        _lostConnection(restartAfter: const Duration(seconds: 3));
        break;
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        _lostConnection(restartAfter: Duration.zero);
        break;
      default:
        break;
    }
  }

  void _lostConnection({required Duration restartAfter}) {
    if (!isBusy) return;
    if (_connectedAt != null && !reconnecting.value) {
      reconnecting.value = true;
      _setDeadline(_reconnectTimeout, () => _fail('Connection lost'));
    }
    // The caller drives the restart, so the two sides never send offers at the same time.
    if (!_outgoing) return;
    final id = _callId;
    _restart?.cancel();
    _restart = Timer(restartAfter, () => _restartIce(id));
  }

  Future<void> _restartIce(String id) async {
    final pc = _pc;
    if (!_live(id) || pc == null || _peerDeviceId == null) return;
    try {
      _canSendIce = false;
      await pc.restartIce();
      final offer = await pc.createOffer();
      final sdp = _tuneOpus(offer.sdp!);
      await pc.setLocalDescription(RTCSessionDescription(sdp, offer.type));
      if (!_live(id)) return;
      await _post('offer', {'sdp': sdp, 'type': offer.type, 'video': _video, 'restart': true});
    } catch (_) {
      // The deadline ends the call if this never succeeds.
    }
  }

  /// Ask Opus for clearer speech (default is ~32 kbit/s) and built-in repair of lost packets.
  static String _tuneOpus(String sdp) {
    final m = RegExp(r'a=rtpmap:(\d+) opus/48000', caseSensitive: false).firstMatch(sdp);
    if (m == null) return sdp;
    final fmtp = RegExp('a=fmtp:${m.group(1)} ([^\r\n]*)');
    return sdp.replaceFirstMapped(fmtp, (f) {
      final params = {
        for (final kv in f.group(1)!.split(';'))
          if (kv.contains('='))
            kv.substring(0, kv.indexOf('=')).trim(): kv.substring(kv.indexOf('=') + 1).trim(),
      };
      params['useinbandfec'] = '1';
      params['maxaveragebitrate'] = '48000';
      return 'a=fmtp:${m.group(1)} ${params.entries.map((e) => '${e.key}=${e.value}').join(';')}';
    });
  }

  /// Let video use enough bandwidth for a sharp 720p picture. WebRTC still adapts downwards on a
  /// weak network, giving up some resolution and some frame rate rather than freezing.
  Future<void> _tuneSenders() async {
    try {
      for (final sender in await _pc?.getSenders() ?? const <RTCRtpSender>[]) {
        if (sender.track?.kind != 'video') continue;
        final params = sender.parameters;
        for (final e in params.encodings ?? const <RTCRtpEncoding>[]) {
          e.maxBitrate = 2000000;
          e.maxFramerate = 30;
        }
        params.degradationPreference = RTCDegradationPreference.BALANCED;
        await sender.setParameters(params);
      }
    } catch (_) {
      // Tuning only; the call works with the defaults.
    }
  }

  // ───────────────────────── ICE candidates ─────────────────────────

  void _scheduleIceFlush() {
    if (!_canSendIce || _localIce.isEmpty || (_iceFlush?.isActive ?? false)) return;
    // Candidates come in bursts; a short pause turns ~20 encrypted inserts into one or two.
    _iceFlush = Timer(const Duration(milliseconds: 120), () {
      if (!_canSendIce || _localIce.isEmpty || !isBusy) return;
      final batch = List.of(_localIce);
      _localIce.clear();
      _post('ice', {'list': batch}).catchError((_) {});
    });
  }

  void _allowLocalIce() {
    _canSendIce = true;
    _scheduleIceFlush();
  }

  Future<void> _drainRemoteIce() async {
    _remoteReady = true;
    final waiting = List.of(_remoteIce);
    _remoteIce.clear();
    for (final c in waiting) {
      await _addRemoteIce(c);
    }
  }

  Future<void> _addRemoteIce(RTCIceCandidate c) async {
    final pc = _pc;
    if (pc == null || !_remoteReady) {
      _remoteIce.add(c); // the phone may still be ringing; keep it for when we answer
      return;
    }
    try {
      await pc.addCandidate(c);
    } catch (_) {} // one unusable candidate mustn't stop the rest
  }

  // ───────────────────────── signaling I/O ─────────────────────────

  /// Encrypt and send one signal for the current call: to the device we're talking to, or to all
  /// of the peer's recent devices while none has answered yet.
  Future<void> _post(String kind, Map<String, dynamic> data,
          {String? fallbackDevice, String? exceptDevice}) =>
      _send(kind, data,
          callId: _callId,
          peer: _peerUserId!,
          conversationId: _conversationId!,
          device: exceptDevice == null ? _peerDeviceId : null,
          fallbackDevice: fallbackDevice,
          exceptDevice: exceptDevice);

  Future<void> _send(
    String kind,
    Map<String, dynamic> data, {
    required String callId,
    required String peer,
    required String conversationId,
    String? device,
    String? fallbackDevice,
    String? exceptDevice,
  }) {
    return _outbox.run(() async {
      final me = _supabase.currentUser!.id;
      final tenantId = await _supabase.currentTenantId();
      final myDevice = await DeviceId.get();
      final targets = device != null ? [device] : await _peerDevices(peer, fallbackDevice);
      targets.remove(exceptDevice);
      if (targets.isEmpty) return;

      final body = jsonEncode({...data, 'c': callId});
      final envs = <String, String>{};
      Object? error;
      for (final d in targets) {
        try {
          final address = await _crypto.sessions.ensureSession(peer, d);
          envs[d] = await _crypto.e2e.encryptText(address, body);
        } catch (e) {
          error = e; // an old, unreachable device mustn't block the others
        }
      }
      if (envs.isEmpty) throw error ?? StateError('No device to call');

      await _supabase.client.from('call_signals').insert({
        'tenant_id': tenantId,
        'conversation_id': conversationId,
        'from_user': me,
        'to_user': peer,
        'kind': kind,
        // Device ids are non-secret (random per install) and needed to pick the session.
        'payload_enc': jsonEncode({'dev': myDevice, 'envs': envs}),
      });
    });
  }

  Future<List<String>> _peerDevices(String userId, String? fallback) async {
    final rows = await _supabase.client
        .from('device_keys')
        .select('device_id')
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(6);
    return {
      for (final r in (rows as List)) r['device_id'] as String,
      if (fallback != null) fallback,
    }.toList();
  }

  void _listenForSignals() {
    final me = _supabase.currentUser?.id;
    if (me == null) {
      _inited = false; // not signed in yet: let the next init() try again
      return;
    }
    _signalSub?.cancel();
    _signalSub = _supabase.client
        .from('call_signals')
        .stream(primaryKey: ['id'])
        .eq('to_user', me)
        .order('created_at', ascending: false)
        .limit(200)
        .listen(_onSignalRows, onError: (_) => _resubscribeSoon(), onDone: _resubscribeSoon);
  }

  /// The realtime stream dies on a socket or token error; without this, no further call would
  /// arrive until the app is restarted.
  void _resubscribeSoon() {
    if (!_inited) return;
    _resubscribe?.cancel();
    _resubscribe = Timer(const Duration(seconds: 3), _listenForSignals);
  }

  void _onSignalRows(List<Map<String, dynamic>> rows) {
    final fresh = [for (final r in rows) if (_handled.add(r['id'] as String)) r]
      ..sort((a, b) => (a['created_at'] as String).compareTo(b['created_at'] as String));
    final cutoff = DateTime.now().toUtc().subtract(_staleSignal);
    final startup = _firstSnapshot;
    _firstSnapshot = false;
    for (final r in fresh) {
      // At startup the table still holds signals from past calls. Don't ring for those.
      if (startup && DateTime.parse(r['created_at'] as String).isBefore(cutoff)) continue;
      _inbox.run(() => _handleSignal(r)).catchError((Object e) {
        // A signal we can't read must not block the ones after it.
        if (kDebugMode) debugPrint('call signal ${r['kind']} failed: $e');
      });
    }
  }

  Future<void> _handleSignal(Map<String, dynamic> r) async {
    await _crypto.ensureReady(_supabase);
    final fromUser = r['from_user'] as String;
    final kind = r['kind'] as String;
    final wrap = jsonDecode(r['payload_enc'] as String) as Map<String, dynamic>;
    final fromDevice = wrap['dev'] as String;
    final env = (wrap['envs'] as Map<String, dynamic>?)?[await DeviceId.get()] as String?;
    if (env == null) return; // meant for another of my devices

    // On receive we don't build a session from a bundle: decryptText establishes it from a
    // PreKey message, or uses the existing session for whisper messages (answer/ice).
    final address = _crypto.sessions.addressFor(fromUser, fromDevice);
    final plaintext = await _crypto.e2e.decryptText(address, env);
    final data = jsonDecode(plaintext) as Map<String, dynamic>;
    final callId = data['c'] as String? ?? '';
    final current = isBusy && callId == _callId && fromUser == _peerUserId;
    final fromPeerDevice = current && fromDevice == _peerDeviceId;

    switch (kind) {
      case 'offer':
        if (data['restart'] == true) {
          if (fromPeerDevice && _pc != null) await _answer(callId, data);
          return;
        }
        if (isBusy) {
          if (!current) {
            await _send('hangup', const {},
                callId: callId,
                peer: fromUser,
                conversationId: r['conversation_id'] as String,
                device: fromDevice);
          }
          return;
        }
        // Match the caller's choice (voice vs video) so we don't turn on the camera for a
        // voice call. Defaults to voice if the field is absent.
        _begin(
          callId: callId,
          conversationId: r['conversation_id'] as String,
          peerUserId: fromUser,
          peerDeviceId: fromDevice,
          video: data['video'] == true,
          outgoing: false,
        );
        _pendingOffer = data; // answered from the UI via acceptIncoming()
        state.value = CallState.ringing;
        // The caller gives up after 45 s and says so; this covers that message getting lost.
        _setDeadline(_ringTimeout + const Duration(seconds: 10), () => hangup(local: false));
        break;

      case 'answer':
        if (!current || !_outgoing || _pc == null) return;
        final first = _peerDeviceId == null;
        if (!first && !fromPeerDevice) return; // another of their devices was quicker
        if (first) {
          _peerDeviceId = fromDevice;
          _answered = true;
          state.value = CallState.connecting;
          _setDeadline(_connectTimeout, _couldNotConnect);
          // Stop their other devices ringing.
          unawaited(_post('hangup', const {}, exceptDevice: fromDevice).catchError((_) {}));
        }
        try {
          await _pc!.setRemoteDescription(RTCSessionDescription(data['sdp'], data['type']));
          await _drainRemoteIce();
          _allowLocalIce();
          if (first) await _applyAudioRoute();
        } catch (e) {
          if (first) await _fail(_describe(e));
        }
        break;

      case 'ice':
        if (!fromPeerDevice) return;
        for (final c in (data['list'] as List).cast<Map<String, dynamic>>()) {
          await _addRemoteIce(RTCIceCandidate(
              c['candidate'] as String?, c['sdpMid'] as String?, c['sdpMLineIndex'] as int?));
        }
        break;

      case 'hangup':
        if (!current) return;
        // Once a device has answered, only that device can end the call.
        if (_peerDeviceId != null && !fromPeerDevice) return;
        if (!_answered) _remoteDeclined = true; // they declined our call
        await hangup(local: false);
        break;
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
    await _applyAudioRoute();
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
    if (!isBusy) return;
    if (local) {
      // Queued before the state is cleared; not awaited, so the screen closes at once.
      unawaited(_post('hangup', const {}).catchError((_) {}));
    }
    _deadline?.cancel();
    _restart?.cancel();
    _iceFlush?.cancel();
    final stream = _localStream;
    final pc = _pc;
    _localStream = null;
    _pc = null;
    _pendingOffer = null;
    _remoteReady = false;
    _canSendIce = false;
    _remoteIce.clear();
    _localIce.clear();
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    remoteVideo.value = false;
    reconnecting.value = false;
    AppLockService.instance.callActive = false;
    unawaited(_writeCallLog());
    state.value = CallState.ended;
    await _release(stream, pc);
    if (!isBusy) await CallForeground.stop();
  }

  /// The caller records one history row per call when it ends. The callee reads the same row
  /// (RLS) and renders it from its own side, so we never double-log.
  Future<void> _writeCallLog() async {
    final peer = _peerUserId;
    final conv = _conversationId;
    if (!_outgoing || peer == null || conv == null) return;

    final CallStatus status;
    int duration = 0;
    if (_connectedAt != null) {
      status = CallStatus.completed;
      duration = DateTime.now().difference(_connectedAt!).inSeconds;
    } else if (_remoteDeclined) {
      status = CallStatus.declined;
    } else {
      status = CallStatus.missed; // no answer / cancelled / never connected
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
    _inited = false;
    FlutterForegroundTask.removeTaskDataCallback(_onForegroundData);
    for (final t in [_deadline, _restart, _iceFlush, _resubscribe]) {
      t?.cancel();
    }
    await CallForeground.stop();
    await _signalSub?.cancel();
    await _release(_localStream, _pc);
    await localRenderer.dispose();
    await remoteRenderer.dispose();
  }
}
