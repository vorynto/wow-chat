import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../profile/user_avatar.dart';
import 'call_service.dart';

/// Full-screen call UI. Handles outgoing (calling), incoming (ringing -> accept/decline), and
/// connected states, for both voice and video. Pops itself when the call ends.
class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    required this.service,
    required this.title,
    this.incoming = false,
    this.peerUserId,
  });

  final CallService service;
  final String title;
  final bool incoming;
  final String? peerUserId;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  @override
  void initState() {
    super.initState();
    widget.service.state.addListener(_onState);
    widget.service.reconnecting.addListener(_onState);
    widget.service.remoteVideo.addListener(_onState);
    // The call may already be over by the time this screen is up (no microphone access, say).
    WidgetsBinding.instance.addPostFrameCallback((_) => _onState());
  }

  bool _closed = false;

  void _onState() {
    if (!mounted || _closed) return;
    if (widget.service.state.value != CallState.ended) {
      setState(() {});
      return;
    }
    _closed = true;
    final reason = widget.service.endReason;
    if (reason != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(reason), duration: const Duration(seconds: 6)));
    }
    Navigator.of(context).maybePop();
  }

  @override
  void dispose() {
    widget.service.state.removeListener(_onState);
    widget.service.reconnecting.removeListener(_onState);
    widget.service.remoteVideo.removeListener(_onState);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.service;
    final st = s.state.value;
    final video = s.isVideo;
    final peerId = widget.peerUserId ?? s.peerUserId;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (video) ...[
            if (!s.remoteVideo.value && peerId != null)
              Center(child: UserAvatar(userId: peerId, radius: 56, fallbackLabel: widget.title)),
            Positioned.fill(
              child: RTCVideoView(s.remoteRenderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
            ),
            Positioned(
              right: 16,
              top: 48,
              width: 110,
              height: 160,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: RTCVideoView(s.localRenderer, mirror: true),
              ),
            ),
          ] else
            // Voice call: no video surfaces — a calm centered avatar + name + status.
            Positioned.fill(
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF14323B), Color(0xFF0B1418)],
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (peerId != null)
                      UserAvatar(userId: peerId, radius: 56, fallbackLabel: widget.title)
                    else
                      const CircleAvatar(radius: 56, child: Icon(Icons.person, size: 56)),
                    const SizedBox(height: 20),
                    Text(widget.title,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 24, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.lock, size: 13, color: Colors.white54),
                      const SizedBox(width: 4),
                      Text(_label(st),
                          style: const TextStyle(color: Colors.white60, fontSize: 15)),
                    ]),
                  ],
                ),
              ),
            ),

          // Status text (video overlay only — voice shows it under the name).
          if (video)
            Positioned(
              top: 60,
              left: 24,
              child: Text('${widget.title} • ${_label(st)}',
                  style: const TextStyle(color: Colors.white, fontSize: 18)),
            ),

          // Controls.
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 48),
              child: widget.incoming && st == CallState.ringing
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _btn(Icons.call_end, Colors.red, () async => s.hangup()),
                        _btn(Icons.call, Colors.green, () async => s.acceptIncoming()),
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        ValueListenableBuilder<bool>(
                          valueListenable: s.muted,
                          builder: (_, m, __) => _btn(m ? Icons.mic_off : Icons.mic,
                              m ? Colors.white : Colors.white24, () => s.toggleMute()),
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: s.speakerOn,
                          builder: (_, spk, __) => _btn(
                              spk ? Icons.volume_up : Icons.hearing,
                              spk ? Colors.white : Colors.white24,
                              () => s.setSpeaker(!spk)),
                        ),
                        if (video) _btn(Icons.cameraswitch, Colors.white24, () => s.switchCamera()),
                        _btn(Icons.call_end, Colors.red, () async => s.hangup()),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  String _label(CallState s) => switch (s) {
        CallState.calling => 'Calling…',
        CallState.ringing => widget.service.isVideo ? 'Incoming video call' : 'Incoming voice call',
        CallState.connecting => 'Connecting…',
        CallState.connected => widget.service.reconnecting.value ? 'Reconnecting…' : 'Connected',
        CallState.ended => 'Ended',
        CallState.idle => '',
      };

  Widget _btn(IconData icon, Color color, VoidCallback onTap) => FloatingActionButton(
        heroTag: icon.codePoint,
        backgroundColor: color,
        onPressed: onTap,
        child: Icon(icon, color: Colors.white),
      );
}
