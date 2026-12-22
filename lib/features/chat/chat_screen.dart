import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:path_provider/path_provider.dart';
import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';

import '../../core/providers.dart';
import '../../core/presence/presence_service.dart';
import '../../core/storage/app_lock.dart';
import '../../core/util/mime.dart';
import '../calls/call_screen.dart';
import '../calls/call_log.dart';
import '../gallery/gallery_repository.dart';
import '../gallery/vault_send.dart';
import '../profile/user_avatar.dart';
import 'chat_repository.dart';
import 'gif_picker_screen.dart';
import 'giphy_service.dart';
import 'link_text.dart';
import 'message_notifier.dart';
import 'message_content.dart';
import 'models.dart';

/// Built-in sticker set (large emoji glyphs; no art assets required, sent E2E as text).
const _stickers = [
  '😀','😂','😍','😎','😭','😡','👍','👎','🙏','👏','🔥','🎉','❤️','💔','💯','🤔',
  '🥳','😴','🤯','😅','🙈','🤝','💪','✌️','👀','🫶','😇','🤗','😏','🥲','🤩','😤',
];

/// A 1:1 encrypted conversation with emoji, stickers, GIFs and tagged replies.
class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({
    super.key,
    required this.conversationId,
    required this.otherUserId,
    required this.otherDeviceId,
    required this.title,
  });

  final String conversationId;
  final String otherUserId;
  final String otherDeviceId;
  final String title;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _input = TextEditingController();
  bool _sending = false;
  bool _showEmoji = false;
  ReplyRef? _replyTo;
  final _scroll = ScrollController();
  final _inputFocus = FocusNode();
  int _lastCount = 0;
  bool _didInitialScroll = false;
  String? _firstUnreadId; // oldest unread incoming message at open (for the "unread" divider)
  String? _highlightId; // message briefly highlighted after tapping a reply quote
  final _msgKeys = <String, GlobalKey>{}; // per-message keys so we can scroll to one
  static const _kUnreadMarker = '__unread_divider__';
  late Stream<List<ChatMessage>> _messages;
  late final Stream<List<CallLog>> _callLogs;
  bool _readReceipts = false;
  bool _marking = false;
  final _vaultDone = <String>{}; // message ids already mirrored into the vault

  // http(s)://… , www.… , or a bare domain.tld[/path]. Labels must be non-empty, so runs of dots
  // inside a sentence ("wait...what") are NOT mistaken for a link.
  static final _urlReg = RegExp(
    r'((https?:\/\/|www\.)[^\s]+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?:\/[^\s]*)?)',
    caseSensitive: false,
  );

  /// Mirror anything shared in this chat into the private Vault: images/videos/documents are
  /// decrypted and re-stored in the encrypted vault; links are saved to the Links tab. Received
  /// media never touches the phone's public gallery — it lives only here.
  void _autoSaveToVault(List<ChatMessage> msgs, String? me) {
    final gallery = ref.read(galleryRepositoryProvider);
    final chat = ref.read(chatRepositoryProvider);
    for (final m in msgs) {
      if (_vaultDone.contains(m.id)) continue;
      _vaultDone.add(m.id);
      final c = m.content;
      if (c == null) continue;
      if (c.fromVault && m.senderId == me) continue; // I sent it from my vault; it's there already
      if (c.isMedia && m.mediaPath != null && c.mediaKey != null) {
        () async {
          try {
            final bytes = await chat.mediaBytes(m.id, m.mediaPath!, c.mediaKey!);
            await gallery.importBytes(
              name: c.mediaName ?? m.id,
              bytes: bytes,
              type: GalleryRepository.typeForMime(c.mediaType ?? ''),
              id: 'msg_${m.id}',
            );
          } catch (_) {}
        }();
      } else if ((c.text ?? '').isNotEmpty) {
        final matches = _urlReg.allMatches(c.text!).toList();
        if (matches.isNotEmpty) {
          final lp = c.linkPreview;
          () async {
            for (final mt in matches) {
              final u = mt.group(0)!;
              // Attach the preview thumbnail/title when this URL is the one we have a preview for.
              final hasPreview = lp != null && (lp.url == u || lp.url.contains(u) || u.contains(Uri.tryParse(lp.url)?.host ?? '###'));
              final thumb = hasPreview && (lp.thumbB64?.isNotEmpty ?? false)
                  ? base64.decode(lp.thumbB64!)
                  : null;
              await gallery.addLink(u,
                  sourceId: 'link_${m.id}_${mt.start}',
                  title: hasPreview ? lp.title : null,
                  thumb: thumb);
            }
          }();
        }
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // Create the streams ONCE. Building them inside build() would resubscribe to Realtime on
    // every setState (e.g. the send spinner), which briefly double-shows a just-sent message.
    _subscribeMessages();
    _callLogs = ref.read(callLogRepositoryProvider).watchForConversation(widget.conversationId);
    // Suppress disguised message alerts for the chat we're actively viewing.
    MessageNotifier.instance.activeConversationId = widget.conversationId;
    // Whether WE send blue (read) receipts. If off, the other side only ever sees double ticks.
    ref.read(privacyRepositoryProvider).load().then((s) {
      if (mounted) setState(() => _readReceipts = s.readReceipts);
    });
  }

  /// (Re)subscribe to the live message stream. Realtime can error or drop (socket reset, token
  /// refresh, a transient crypto/DB hiccup); a single stream is created in initState and never
  /// recovers on its own, which would leave the chat blank. Calling this inside setState hands
  /// the StreamBuilder a fresh stream so "Retry" actually reconnects.
  void _subscribeMessages() {
    _messages = ref.read(chatRepositoryProvider).watchMessages(
          conversationId: widget.conversationId,
          otherUserId: widget.otherUserId,
          otherDeviceId: widget.otherDeviceId,
        );
  }

  /// Shown when the message stream errors instead of silently rendering an empty chat (which
  /// looked to users like their messages had vanished). Surfaces the real cause and lets them
  /// reconnect without leaving the screen.
  Widget _streamError(Object? error) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 40, color: Colors.grey),
            const SizedBox(height: 12),
            const Text(
              "Couldn't load this chat",
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              '$error',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: () => setState(_subscribeMessages),
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  /// When the other side's messages are on screen, acknowledge them: read (blue) if our
  /// read-receipts are on, otherwise just delivered (double). Guarded so we don't spam the RPC.
  void _ackIncoming(List<ChatMessage> msgs, String? me) {
    if (me == null || _marking) return;
    final incoming = msgs.where((m) => m.senderId != me);
    final needRead = _readReceipts && incoming.any((m) => m.readAt == null);
    final needDelivered = incoming.any((m) => m.deliveredAt == null);
    if (!needRead && !needDelivered) return;
    _marking = true;
    final repo = ref.read(chatRepositoryProvider);
    final fut = _readReceipts
        ? repo.markRead(widget.conversationId)
        : repo.markDelivered(widget.conversationId);
    fut.whenComplete(() => _marking = false);
  }

  /// Delivery/read ticks for OUR OWN messages (WhatsApp-style).
  Widget _ticks(ChatMessage m) {
    final read = m.readAt != null;
    final delivered = m.deliveredAt != null;
    return Icon(
      delivered || read ? Icons.done_all : Icons.check,
      size: 13,
      color: read ? const Color(0xFF53BDEB) : Colors.white.withValues(alpha: 0.6),
    );
  }

  @override
  void dispose() {
    if (MessageNotifier.instance.activeConversationId == widget.conversationId) {
      MessageNotifier.instance.activeConversationId = null;
    }
    _scroll.dispose();
    _inputFocus.dispose();
    _input.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      // Run again next frame: media/link cards can grow the list after the first jump.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    });
  }

  static String _fmtTime(DateTime d) {
    final l = d.toLocal();
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    final ap = l.hour < 12 ? 'AM' : 'PM';
    return '$h:${l.minute.toString().padLeft(2, '0')} $ap';
  }

  String _lastSeenText(DateTime ls) {
    final now = DateTime.now();
    final day = DateTime(ls.year, ls.month, ls.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(day).inDays;
    final time = _fmtTime(ls);
    if (diff == 0) return 'last seen today at $time';
    if (diff == 1) return 'last seen yesterday at $time';
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return 'last seen ${ls.day} ${months[ls.month - 1]} at $time';
  }

  static String _fmtDay(DateTime d) {
    final now = DateTime.now();
    final day = DateTime(d.year, d.month, d.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  Widget _dayChip(DateTime day) => Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(_fmtDay(day),
              style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.w600)),
        ),
      );

  Widget _unreadDivider() => Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.symmetric(vertical: 4),
        color: Colors.tealAccent.withValues(alpha: 0.12),
        child: const Center(
          child: Text('Unread messages',
              style: TextStyle(fontSize: 11, color: Colors.tealAccent, fontWeight: FontWeight.w600)),
        ),
      );

  static DateTime _tsOf(dynamic e) =>
      e is ChatMessage ? e.createdAt : (e as CallLog).createdAt;

  static String _callDuration(int sec) {
    if (sec <= 0) return '';
    final m = sec ~/ 60, s = sec % 60;
    return m > 0 ? ' · $m:${s.toString().padLeft(2, '0')}' : ' · ${s}s';
  }

  /// A centered "call event" chip in the timeline (WhatsApp-style missed/incoming/outgoing).
  Widget _callEventRow(CallLog c, String? me) {
    final outgoing = me != null && c.outgoingFor(me);
    final (icon, color) = switch ((outgoing, c.status)) {
      (true, _) => (Icons.call_made, Colors.greenAccent),
      (false, CallStatus.completed) => (Icons.call_received, Colors.lightBlueAccent),
      _ => (Icons.call_missed, Colors.redAccent),
    };
    final label = outgoing
        ? (c.video ? 'Outgoing video call' : 'Outgoing voice call')
        : (c.status == CallStatus.completed
            ? (c.video ? 'Incoming video call' : 'Incoming voice call')
            : (c.status == CallStatus.declined ? 'Call declined' : 'Missed call'));
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(c.video ? Icons.videocam : Icons.call, size: 16, color: color),
          const SizedBox(width: 8),
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 6),
          Text('$label${_callDuration(c.durationSec)} · ${_fmtTime(c.createdAt)}',
              style: const TextStyle(fontSize: 12, color: Colors.white70)),
        ]),
      ),
    );
  }

  Future<int> get _ttl async =>
      (await ref.read(privacyRepositoryProvider).load()).defaultMsgTtlSec;

  void _setReply(ChatMessage m) {
    final preview = m.content?.previewText() ?? (m.text ?? '');
    setState(() {
      _replyTo = ReplyRef(id: m.id, preview: preview, sender: m.senderId);
      _showEmoji = false; // make room for the keyboard
    });
    // Open the keyboard automatically so you can type the reply right away.
    _inputFocus.requestFocus();
  }

  /// Scroll to a message (tapping a reply quote) and flash it so the original is easy to find.
  void _scrollToMessage(String id) {
    final ctx = _msgKeys[id]?.currentContext;
    if (ctx == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Original message isn’t loaded here'), duration: Duration(seconds: 1)));
      return;
    }
    Scrollable.ensureVisible(ctx,
        alignment: 0.3, duration: const Duration(milliseconds: 300), curve: Curves.easeInOut);
    setState(() => _highlightId = id);
    Future.delayed(const Duration(milliseconds: 1600), () {
      if (mounted && _highlightId == id) setState(() => _highlightId = null);
    });
  }

  /// Initial positioning when the chat opens: land on the first unread message (WhatsApp-style),
  /// or at the very bottom when everything is already read.
  void _initialScroll() {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    final fu = _firstUnreadId;
    if (fu != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _msgKeys[fu]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(ctx, alignment: 0.12, duration: const Duration(milliseconds: 250));
        }
      });
    }
  }

  void _clearReply() => setState(() => _replyTo = null);

  Future<void> _run(Future<void> Function(ReplyRef? reply, int ttl) action) async {
    final reply = _replyTo;
    setState(() => _sending = true);
    try {
      await action(reply, await _ttl);
      _clearReply();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final repo = ref.read(chatRepositoryProvider);
    await _run((reply, ttl) async {
      await repo.sendText(
        conversationId: widget.conversationId,
        otherUserId: widget.otherUserId,
        otherDeviceId: widget.otherDeviceId,
        text: text,
        replyTo: reply,
        ttlSec: ttl,
      );
      _input.clear();
    });
  }

  Future<void> _sendSticker(String sticker) async {
    final repo = ref.read(chatRepositoryProvider);
    await _run((reply, ttl) => repo.sendSticker(
          conversationId: widget.conversationId,
          otherUserId: widget.otherUserId,
          otherDeviceId: widget.otherDeviceId,
          sticker: sticker,
          replyTo: reply,
          ttlSec: ttl,
        ));
  }

  /// Release the auto-lock hold a moment after an external picker returns, so a trailing
  /// `paused` during the return transition can't still lock us back to the decoy.
  void _releaseHoldSoon() {
    Future.delayed(const Duration(milliseconds: 700), AppLockService.instance.endExternal);
  }

  Future<void> _attach({FileType type = FileType.any}) async {
    AppLockService.instance.beginExternal();
    FilePickerResult? res;
    try {
      res = await FilePicker.platform.pickFiles(type: type, withData: true);
    } finally {
      _releaseHoldSoon();
    }
    if (res == null || res.files.isEmpty || res.files.first.bytes == null) return;
    final f = res.files.first;
    final repo = ref.read(chatRepositoryProvider);
    await _run((reply, ttl) => repo.sendMedia(
          conversationId: widget.conversationId,
          otherUserId: widget.otherUserId,
          otherDeviceId: widget.otherDeviceId,
          fileName: f.name,
          mimeType: mimeForName(f.name),
          bytes: f.bytes!,
          replyTo: reply,
          ttlSec: ttl,
        ));
  }

  Future<void> _captureCamera() async {
    AppLockService.instance.beginExternal();
    XFile? shot;
    try {
      shot = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 85);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Camera failed: $e')));
      }
    } finally {
      _releaseHoldSoon();
    }
    if (shot == null) return;
    final file = shot;
    final bytes = await file.readAsBytes();
    final name = file.name.isEmpty ? 'photo.jpg' : file.name;
    final repo = ref.read(chatRepositoryProvider);
    await _run((reply, ttl) => repo.sendMedia(
          conversationId: widget.conversationId,
          otherUserId: widget.otherUserId,
          otherDeviceId: widget.otherDeviceId,
          fileName: name,
          mimeType: 'image/jpeg',
          bytes: bytes,
          replyTo: reply,
          ttlSec: ttl,
        ));
  }

  Future<void> _sendGif() async {
    final url = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const GifPickerScreen()),
    );
    if (url == null) return;
    final repo = ref.read(chatRepositoryProvider);
    await _run((reply, ttl) async {
      final bytes = await GiphyService().download(url);
      await repo.sendMedia(
        conversationId: widget.conversationId,
        otherUserId: widget.otherUserId,
        otherDeviceId: widget.otherDeviceId,
        fileName: 'animated.gif',
        mimeType: 'image/gif',
        bytes: bytes,
        replyTo: reply,
        ttlSec: ttl,
      );
    });
  }

  Future<void> _pickSticker() async {
    final s = await showModalBottomSheet<String>(
      context: context,
      builder: (_) => SafeArea(
        child: GridView.count(
          crossAxisCount: 6,
          shrinkWrap: true,
          padding: const EdgeInsets.all(12),
          children: [
            for (final s in _stickers)
              InkWell(
                onTap: () => Navigator.of(context).pop(s),
                child: Center(child: Text(s, style: const TextStyle(fontSize: 30))),
              ),
          ],
        ),
      ),
    );
    if (s != null) await _sendSticker(s);
  }

  /// Pick items from the private vault and send them here, one message each.
  Future<void> _sendFromVault() async {
    final vault = ref.read(galleryRepositoryProvider);
    final repo = ref.read(chatRepositoryProvider);
    final items = await Navigator.of(context).push<List<GalleryItem>>(
      MaterialPageRoute(builder: (_) => VaultPickerScreen(repo: vault)),
    );
    if (items == null || items.isEmpty || !mounted) return;
    await _run((reply, ttl) async {
      for (var i = 0; i < items.length; i++) {
        await sendVaultItem(
          chat: repo,
          vault: vault,
          item: items[i],
          conversationId: widget.conversationId,
          otherUserId: widget.otherUserId,
          otherDeviceId: widget.otherDeviceId,
          replyTo: i == 0 ? reply : null,
          ttlSec: ttl,
        );
      }
    });
  }

  Future<void> _openFile(ChatMessage m) async {
    final c = m.content;
    if (c == null || m.mediaPath == null || c.mediaKey == null) return;
    try {
      final repo = ref.read(chatRepositoryProvider);
      final bytes = await repo.mediaBytes(m.id, m.mediaPath!, c.mediaKey!);
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${c.mediaName ?? m.id}');
      await file.writeAsBytes(bytes);
      AppLockService.instance.suppressNextLeave();
      await OpenFilex.open(file.path);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Open failed: $e')));
      }
    }
  }

  Future<void> _deleteConversation() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: const Text('This removes the chat and its messages for everyone in it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(chatRepositoryProvider).deleteConversation(widget.conversationId);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Delete failed: $e')));
      }
    }
  }

  void _onMessageLongPress(ChatMessage m, bool mine) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.reply),
            title: const Text('Reply'),
            onTap: () { Navigator.pop(ctx); _setReply(m); },
          ),
          if (mine)
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete message'),
              onTap: () async {
                Navigator.pop(ctx);
                try {
                  await ref.read(chatRepositoryProvider).deleteMessage(m.id);
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Delete failed: $e')));
                  }
                }
              },
            ),
        ]),
      ),
    );
  }

  void _openAttachSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF121A24),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Wrap(
            spacing: 20,
            runSpacing: 20,
            alignment: WrapAlignment.start,
            children: [
              _attachTile(ctx, Icons.photo_library_rounded, 'Gallery', const Color(0xFF7C4DFF),
                  () => _attach(type: FileType.media)),
              _attachTile(ctx, Icons.lock_person_rounded, 'Vault', const Color(0xFF14B8A6),
                  _sendFromVault),
              _attachTile(ctx, Icons.photo_camera_rounded, 'Camera', const Color(0xFFEC4899),
                  _captureCamera),
              _attachTile(ctx, Icons.description_rounded, 'Document', const Color(0xFF6366F1),
                  () => _attach(type: FileType.any)),
              _attachTile(ctx, Icons.gif_box_rounded, 'GIF', const Color(0xFFF59E0B), _sendGif),
              _attachTile(ctx, Icons.sticky_note_2_rounded, 'Sticker', const Color(0xFF10B981),
                  _pickSticker),
            ],
          ),
        ),
      ),
    );
  }

  Widget _attachTile(BuildContext ctx, IconData icon, String label, Color color, VoidCallback onTap) {
    final w = (MediaQuery.of(ctx).size.width - 32 - 60) / 4; // 4 across
    return SizedBox(
      width: w,
      child: GestureDetector(
        onTap: () { Navigator.pop(ctx); onTap(); },
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            height: 60, width: 60,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
            child: Icon(icon, color: color, size: 28),
          ),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
      ),
    );
  }

  Future<void> _startCall({required bool video}) async {
    final calls = ref.read(callServiceProvider);
    await calls.init();
    if (!mounted || calls.isBusy) return;
    // Open the call screen straight away; setting up keys and the camera takes a moment. A
    // failure ends the call with a reason, which the call screen shows.
    calls.startCall(
      conversationId: widget.conversationId,
      peerUserId: widget.otherUserId,
      peerDeviceId: widget.otherDeviceId,
      video: video,
    );
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CallScreen(
          service: calls, title: widget.title, peerUserId: widget.otherUserId),
    ));
  }

  // ───────────────────────── rendering ─────────────────────────
  Widget _replyQuote(ReplyRef r, String? me) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _scrollToMessage(r.id), // tap the quote → jump to the original message
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.25),
          border: const Border(left: BorderSide(color: Colors.tealAccent, width: 3)),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          '${r.sender == me ? 'You' : widget.title}: ${r.preview}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ),
    );
  }

  Widget _mediaInline(ChatMessage m) {
    final c = m.content!;
    final repo = ref.read(chatRepositoryProvider);
    if (c.isImageLike) {
      return GestureDetector(
        onTap: () => _openMedia(m),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220, maxWidth: 240),
          child: FutureBuilder<Uint8List>(
            future: repo.mediaBytes(m.id, m.mediaPath!, c.mediaKey!),
            builder: (_, snap) => snap.hasData
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(snap.data!, fit: BoxFit.cover, gaplessPlayback: true))
                : const SizedBox(height: 120, width: 120, child: Center(child: CircularProgressIndicator())),
          ),
        ),
      );
    }
    if (c.isVideo) {
      return GestureDetector(
        onTap: () => _openMedia(m),
        child: Container(
          height: 150, width: 220,
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
          child: const Center(child: Icon(Icons.play_circle_fill, size: 54, color: Colors.white)),
        ),
      );
    }
    return InkWell(
      onTap: () => _openMedia(m),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.insert_drive_file, size: 20),
        const SizedBox(width: 6),
        Flexible(child: Text(c.mediaName ?? 'File')),
        const SizedBox(width: 6),
        const Icon(Icons.open_in_new, size: 16),
      ]),
    );
  }

  /// Open shared media: images/videos in an in-app viewer, documents in their external app.
  Future<void> _openMedia(ChatMessage m) async {
    final c = m.content;
    if (c == null) return;
    if (c.isImageLike || c.isVideo) {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => _ChatMediaViewer(message: m, repo: ref.read(chatRepositoryProvider)),
      ));
    } else {
      await _openFile(m);
    }
  }

  Widget _body(ChatMessage m, bool mine, String? me) {
    if (m.decryptFailed) return const Text('[unable to decrypt]');
    final c = m.content;
    final reply = c?.replyTo;

    Widget main;
    if (c != null && c.isSticker) {
      main = Text(c.sticker ?? '', style: const TextStyle(fontSize: 48));
    } else if (c != null && c.isMedia) {
      main = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _mediaInline(m),
        if ((c.caption ?? '').isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 4), child: LinkText(c.caption!)),
      ]);
    } else {
      final t = m.text ?? (mine ? '[sent]' : '…');
      final lp = c?.linkPreview;
      main = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        if (lp != null) _linkPreviewCard(lp),
        LinkText(t),
      ]);
    }

    if (reply == null) return main;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_replyQuote(reply, me), main]);
  }

  Widget _linkPreviewCard(LinkPreview lp) {
    final thumb = lp.thumbB64 == null || lp.thumbB64!.isEmpty ? null : base64.decode(lp.thumbB64!);
    final host = Uri.tryParse(lp.url)?.host ?? '';
    Widget? image;
    if (thumb != null) {
      image = Image.memory(thumb, height: 130, width: 260, fit: BoxFit.cover, gaplessPlayback: true);
    } else if ((lp.imageUrl ?? '').isNotEmpty) {
      // Fallback: load the preview image over the network when byte-embed wasn't possible.
      image = Image.network(
        lp.imageUrl!,
        height: 130, width: 260, fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        loadingBuilder: (ctx, child, p) =>
            p == null ? child : const SizedBox(height: 130, width: 260, child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    return GestureDetector(
      onTap: () => _openLink(lp.url),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        constraints: const BoxConstraints(maxWidth: 260),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (image != null)
            ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
              child: image,
            ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if ((lp.title ?? '').isNotEmpty)
                Text(lp.title!, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              if ((lp.description ?? '').isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(lp.description!, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: Colors.white70)),
                ),
              if (host.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(host, style: const TextStyle(fontSize: 10, color: Colors.tealAccent)),
                ),
            ]),
          ),
        ]),
      ),
    );
  }

  Future<void> _openLink(String url) async {
    final uri = Uri.tryParse(url.startsWith(RegExp(r'https?://')) ? url : 'https://$url');
    if (uri == null) return;
    AppLockService.instance.suppressNextLeave();
    try { await launchUrl(uri, mode: LaunchMode.externalApplication); } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.read(supabaseServiceProvider).currentUser?.id;
    final stickerIsBubbleless = true;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: () => showUserAvatar(context, ref,
              userId: widget.otherUserId, label: widget.title),
          child: Row(
            children: [
              UserAvatar(userId: widget.otherUserId, radius: 18, fallbackLabel: widget.title),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.title, overflow: TextOverflow.ellipsis),
                    ValueListenableBuilder<int>(
                      valueListenable: PresenceService.instance.tick,
                      builder: (_, __, ___) {
                        final online = PresenceService.instance.isOnline(widget.otherUserId);
                        final ls = PresenceService.instance.lastSeenOf(widget.otherUserId);
                        if (online) {
                          return Row(mainAxisSize: MainAxisSize.min, children: [
                            Container(width: 7, height: 7, decoration: const BoxDecoration(
                                color: Color(0xFF25D366), shape: BoxShape.circle)),
                            const SizedBox(width: 5),
                            const Text('online', style: TextStyle(fontSize: 11, color: Colors.white70)),
                          ]);
                        }
                        final text = ls != null ? _lastSeenText(ls) : 'end-to-end encrypted';
                        return SizedBox(
                          height: 15,
                          child: _MarqueeText(
                            text,
                            style: TextStyle(
                                fontSize: 11, color: Colors.white.withValues(alpha: 0.7)),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(icon: const Icon(Icons.call), onPressed: () => _startCall(video: false)),
          IconButton(icon: const Icon(Icons.videocam), onPressed: () => _startCall(video: true)),
          PopupMenuButton<String>(
            onSelected: (v) { if (v == 'delete') _deleteConversation(); },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'delete', child: Text('Delete conversation')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: StreamBuilder<List<ChatMessage>>(
              stream: _messages,
              builder: (context, snap) {
                // Don't swallow stream errors into an empty list — that rendered a blank chat
                // with no explanation. Show the cause and a Retry that re-subscribes.
                if (snap.hasError) return _streamError(snap.error);
                final msgs = snap.data ?? const <ChatMessage>[];
                return StreamBuilder<List<CallLog>>(
                  stream: _callLogs,
                  builder: (context, csnap) {
                    final calls = csnap.data ?? const <CallLog>[];
                    // Merge messages + call events by time (oldest first, newest at bottom).
                    final events = <dynamic>[...msgs, ...calls]
                      ..sort((a, b) => _tsOf(a).compareTo(_tsOf(b)));

                    // On first open, find the oldest unread incoming message — that's where we land,
                    // and where the "Unread messages" divider goes.
                    if (!_didInitialScroll && _firstUnreadId == null) {
                      for (final mm in msgs) {
                        if (mm.senderId != me && mm.readAt == null) { _firstUnreadId = mm.id; break; }
                      }
                    }

                    // Interleave day separators (and the unread divider).
                    final items = <Object>[]; // DateTime=header, String=unread divider, ChatMessage, CallLog
                    DateTime? lastDay;
                    for (final e in events) {
                      final d = _tsOf(e).toLocal();
                      final day = DateTime(d.year, d.month, d.day);
                      if (lastDay == null || day != lastDay) { items.add(day); lastDay = day; }
                      if (e is ChatMessage && e.id == _firstUnreadId) items.add(_kUnreadMarker);
                      items.add(e as Object);
                    }
                    // Position the view: first open → first unread (or bottom); later growth → bottom.
                    // Wait for the first non-empty snapshot so an initial empty emit can't consume it.
                    if (!_didInitialScroll) {
                      if (events.isNotEmpty) {
                        _didInitialScroll = true;
                        _lastCount = events.length;
                        WidgetsBinding.instance.addPostFrameCallback((_) => _initialScroll());
                      }
                    } else if (events.length != _lastCount) {
                      _lastCount = events.length;
                      _scrollToBottom();
                    }
                    // Acknowledge the other side's messages now that they're on screen.
                    _ackIncoming(msgs, me);
                    // Mirror shared media/links into the private vault.
                    _autoSaveToVault(msgs, me);

                    return ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.all(12),
                      itemCount: items.length,
                      itemBuilder: (_, i) {
                        final item = items[i];
                        if (item is DateTime) return _dayChip(item);
                        if (item is String) return _unreadDivider();
                        if (item is CallLog) return _callEventRow(item, me);
                        final m = item as ChatMessage;
                    final mine = m.senderId == me;
                    final bubbleless = stickerIsBubbleless && (m.content?.isSticker ?? false);
                    final msgKey = _msgKeys.putIfAbsent(m.id, () => GlobalKey());
                    return AnimatedContainer(
                      key: msgKey,
                      duration: const Duration(milliseconds: 300),
                      color: _highlightId == m.id
                          ? Colors.tealAccent.withValues(alpha: 0.18)
                          : Colors.transparent,
                      child: Dismissible(
                      key: ValueKey('sw_${m.id}'),
                      direction: DismissDirection.startToEnd,
                      dismissThresholds: const {DismissDirection.startToEnd: 0.28},
                      confirmDismiss: (_) async {
                        _setReply(m); // swipe-right to reply (WhatsApp), then snap back
                        return false;
                      },
                      background: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 20),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Icon(Icons.reply, color: Colors.tealAccent),
                        ),
                      ),
                      child: Align(
                      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                      child: GestureDetector(
                        onLongPress: () => _onMessageLongPress(m, mine),
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          padding: bubbleless
                              ? EdgeInsets.zero
                              : const EdgeInsets.fromLTRB(12, 8, 10, 6),
                          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
                          decoration: bubbleless
                              ? null
                              : BoxDecoration(
                                  color: mine ? Colors.teal.shade700 : Colors.grey.shade800,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _body(m, mine, me),
                              const SizedBox(height: 2),
                              Row(mainAxisSize: MainAxisSize.min, children: [
                                Text(_fmtTime(m.createdAt),
                                    style: TextStyle(
                                        fontSize: 10, color: Colors.white.withValues(alpha: 0.6))),
                                if (mine) ...[
                                  const SizedBox(width: 4),
                                  _ticks(m),
                                ],
                              ]),
                            ],
                          ),
                        ),
                      ),
                      ),
                    ),
                    );
                      },
                    );
                  },
                );
              },
            ),
          ),
          if (_replyTo != null)
            Container(
              color: Colors.black26,
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(children: [
                const Icon(Icons.reply, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Replying: ${_replyTo!.preview}',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                IconButton(icon: const Icon(Icons.close, size: 18), onPressed: _clearReply),
              ]),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // Rounded message pill (WhatsApp-style).
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF1F2733),
                        borderRadius: BorderRadius.circular(26),
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: Icon(_showEmoji ? Icons.keyboard : Icons.emoji_emotions_outlined,
                                color: Colors.grey.shade400),
                            onPressed: () => setState(() => _showEmoji = !_showEmoji),
                          ),
                          Expanded(
                            child: ConstrainedBox(
                              // Grow upward as text is typed (WhatsApp/Claude-style), up to a
                              // comfortable cap, then scroll inside.
                              constraints: const BoxConstraints(minHeight: 24, maxHeight: 140),
                              child: TextField(
                                controller: _input,
                                focusNode: _inputFocus,
                                minLines: 1,
                                maxLines: 8,
                                keyboardType: TextInputType.multiline,
                                textInputAction: TextInputAction.newline,
                                onTap: () => setState(() => _showEmoji = false),
                                style: const TextStyle(fontSize: 16),
                                decoration: const InputDecoration(
                                  hintText: 'Message',
                                  border: InputBorder.none,
                                  isDense: true,
                                  contentPadding: EdgeInsets.symmetric(vertical: 10),
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.attach_file, color: Colors.grey.shade400),
                            onPressed: _sending ? null : _openAttachSheet,
                          ),
                          const SizedBox(width: 4),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Green round send / mic button.
                  AnimatedBuilder(
                    animation: _input,
                    builder: (_, __) {
                      final hasText = _input.text.trim().isNotEmpty;
                      return GestureDetector(
                        onTap: (_sending || !hasText) ? null : _send,
                        child: CircleAvatar(
                          radius: 26,
                          backgroundColor: const Color(0xFF25D366),
                          child: _sending
                              ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : Icon(hasText ? Icons.send : Icons.mic, color: Colors.white),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          if (_showEmoji)
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Down-arrow to close the emoji sheet and drop back to the chat after picking.
                Container(
                  color: Colors.black,
                  height: 36,
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.keyboard_arrow_down, color: Colors.white70),
                    onPressed: () => setState(() => _showEmoji = false),
                  ),
                ),
                SizedBox(
                  height: 256,
                  child: EmojiPicker(
                    textEditingController: _input,
                    config: const Config(
                  height: 256,
                  emojiViewConfig: EmojiViewConfig(backgroundColor: Colors.black),
                  categoryViewConfig: CategoryViewConfig(
                    backgroundColor: Colors.black,
                    iconColorSelected: Colors.white,
                    indicatorColor: Color(0xFF25D366),
                  ),
                  bottomActionBarConfig: BottomActionBarConfig(backgroundColor: Colors.black),
                  searchViewConfig: SearchViewConfig(backgroundColor: Colors.black),
                ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Full-screen viewer for a chat image or video. Decrypts the media in memory (image) or to a
/// temporary file (video) that is deleted on close, so plaintext never lingers.
class _ChatMediaViewer extends StatefulWidget {
  const _ChatMediaViewer({required this.message, required this.repo});
  final ChatMessage message;
  final ChatRepository repo;
  @override
  State<_ChatMediaViewer> createState() => _ChatMediaViewerState();
}

class _ChatMediaViewerState extends State<_ChatMediaViewer> {
  Uint8List? _imageBytes;
  VideoPlayerController? _video;
  String? _tempPath;
  String? _error;

  bool get _isVideo => widget.message.content?.isVideo ?? false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final m = widget.message;
    final c = m.content!;
    try {
      final bytes = await widget.repo.mediaBytes(m.id, m.mediaPath!, c.mediaKey!);
      if (_isVideo) {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/${m.id}_${c.mediaName ?? 'video.mp4'}');
        await f.writeAsBytes(bytes, flush: true);
        _tempPath = f.path;
        final ctrl = VideoPlayerController.file(f);
        await ctrl.initialize();
        await ctrl.setLooping(true);
        await ctrl.play();
        if (mounted) setState(() => _video = ctrl);
      } else {
        if (mounted) setState(() => _imageBytes = bytes);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    if (_tempPath != null) {
      try { File(_tempPath!).deleteSync(); } catch (_) {}
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.message.content?.mediaName ?? '';
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: Text(name)),
      body: Center(
        child: _error != null
            ? Text('Could not open: $_error', style: const TextStyle(color: Colors.white70))
            : _isVideo
                ? (_video == null
                    ? const CircularProgressIndicator()
                    : AspectRatio(aspectRatio: _video!.value.aspectRatio, child: VideoPlayer(_video!)))
                : (_imageBytes == null
                    ? const CircularProgressIndicator()
                    : InteractiveViewer(child: Image.memory(_imageBytes!))),
      ),
    );
  }
}

/// A single-line label that auto-scrolls horizontally (left-ward, revealing the end) when its
/// text is too wide to fit — so a long "last seen …" line is fully readable instead of being
/// clipped next to the call buttons. Stays still when the text already fits.
class _MarqueeText extends StatefulWidget {
  const _MarqueeText(this.text, {required this.style});
  final String text;
  final TextStyle style;

  @override
  State<_MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<_MarqueeText> with SingleTickerProviderStateMixin {
  final _sc = ScrollController();
  late final AnimationController _ac;

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(vsync: this, duration: const Duration(seconds: 7))
      ..addListener(_tick)
      ..repeat();
  }

  void _tick() {
    if (!_sc.hasClients) return;
    final max = _sc.position.maxScrollExtent;
    if (max <= 0) return; // text fits — nothing to scroll
    // Hold at each end (~18% of the cycle) so the start and end are readable, scroll linearly
    // between. One continuous cycle per repeat of the controller.
    const hold = 0.18;
    final v = _ac.value;
    double frac;
    if (v < hold) {
      frac = 0;
    } else if (v > 1 - hold) {
      frac = 1;
    } else {
      frac = (v - hold) / (1 - 2 * hold);
    }
    _sc.jumpTo(max * frac.clamp(0.0, 1.0));
  }

  @override
  void didUpdateWidget(_MarqueeText old) {
    super.didUpdateWidget(old);
    // New text (e.g. the minute ticked over) — restart from the left.
    if (old.text != widget.text && _sc.hasClients) _sc.jumpTo(0);
  }

  @override
  void dispose() {
    _ac.dispose();
    _sc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      controller: _sc,
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      child: Text(widget.text, maxLines: 1, softWrap: false, style: widget.style),
    );
  }
}
