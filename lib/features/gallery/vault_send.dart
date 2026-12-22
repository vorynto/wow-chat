import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/util/mime.dart';
import '../chat/chat_repository.dart';
import '../chat/message_content.dart';
import '../profile/user_avatar.dart';
import 'gallery_repository.dart';

/// Send one vault item into a 1:1 chat. Files are decrypted in memory and re-encrypted for the
/// recipient like any other attachment; the vault copy is left untouched. Links go as text.
Future<void> sendVaultItem({
  required ChatRepository chat,
  required GalleryRepository vault,
  required GalleryItem item,
  required String conversationId,
  required String otherUserId,
  required String otherDeviceId,
  ReplyRef? replyTo,
  int? ttlSec,
}) async {
  if (item.isLink) {
    await chat.sendText(
      conversationId: conversationId,
      otherUserId: otherUserId,
      otherDeviceId: otherDeviceId,
      text: item.url ?? item.name,
      replyTo: replyTo,
      ttlSec: ttlSec,
    );
    return;
  }
  await chat.sendMedia(
    conversationId: conversationId,
    otherUserId: otherUserId,
    otherDeviceId: otherDeviceId,
    fileName: item.name.isEmpty ? 'file' : item.name,
    mimeType: mimeForName(item.name, vaultType: item.type),
    bytes: await vault.bytes(item),
    replyTo: replyTo,
    ttlSec: ttlSec,
    fromVault: true,
  );
}

/// From the vault: pick a chat, then send [item] there.
Future<void> shareVaultItem(BuildContext context, WidgetRef ref, GalleryItem item) async {
  final messenger = ScaffoldMessenger.of(context);
  final chat = ref.read(chatRepositoryProvider);
  final vault = ref.read(galleryRepositoryProvider);
  final privacy = ref.read(privacyRepositoryProvider);

  final target = await showModalBottomSheet<_ChatTarget>(
    context: context,
    builder: (_) => _ChatPickerSheet(chat: chat),
  );
  if (target == null) return;

  messenger.showSnackBar(SnackBar(
    content: Text('Sending to @${target.handle}…'),
    duration: const Duration(minutes: 5), // replaced as soon as the send settles
  ));
  String result;
  try {
    await sendVaultItem(
      chat: chat,
      vault: vault,
      item: item,
      conversationId: target.conversationId,
      otherUserId: target.userId,
      otherDeviceId: target.deviceId,
      ttlSec: (await privacy.load()).defaultMsgTtlSec,
    );
    result = 'Sent to @${target.handle}';
  } catch (e) {
    result = 'Could not send: $e';
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(result)));
}

class _ChatTarget {
  const _ChatTarget(this.conversationId, this.userId, this.handle, this.deviceId);
  final String conversationId;
  final String userId;
  final String handle;
  final String deviceId;
}

class _ChatPickerSheet extends StatefulWidget {
  const _ChatPickerSheet({required this.chat});
  final ChatRepository chat;
  @override
  State<_ChatPickerSheet> createState() => _ChatPickerSheetState();
}

class _ChatPickerSheetState extends State<_ChatPickerSheet> {
  late final Future<List<_ChatTarget>> _targets = _load();

  Future<List<_ChatTarget>> _load() async {
    final out = <_ChatTarget>[];
    for (final c in await widget.chat.listConversations()) {
      if (c.isGroup) continue;
      final p = await widget.chat.conversationPeer(c.id);
      if (p?.deviceId == null) continue;
      out.add(_ChatTarget(c.id, p!.userId, p.handle, p.deviceId!));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: FutureBuilder<List<_ChatTarget>>(
        future: _targets,
        builder: (_, snap) {
          if (snap.hasError) {
            return SizedBox(
                height: 160, child: Center(child: Text('Couldn’t load chats: ${snap.error}')));
          }
          if (!snap.hasData) {
            return const SizedBox(height: 160, child: Center(child: CircularProgressIndicator()));
          }
          final targets = snap.data!;
          if (targets.isEmpty) {
            return const SizedBox(
                height: 160, child: Center(child: Text('Start a chat first, then send to it.')));
          }
          return ListView(
            shrinkWrap: true,
            children: [
              const ListTile(title: Text('Send to', style: TextStyle(fontWeight: FontWeight.w600))),
              for (final t in targets)
                ListTile(
                  leading: UserAvatar(userId: t.userId, fallbackLabel: t.handle),
                  title: Text('@${t.handle}'),
                  onTap: () => Navigator.of(context).pop(t),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// From a chat: choose one or more vault items to send. Pops with the chosen items.
class VaultPickerScreen extends StatefulWidget {
  const VaultPickerScreen({super.key, required this.repo});
  final GalleryRepository repo;
  @override
  State<VaultPickerScreen> createState() => _VaultPickerScreenState();
}

class _VaultPickerScreenState extends State<VaultPickerScreen> {
  late final Future<List<GalleryItem>> _items = widget.repo.list();
  final _picked = <String, GalleryItem>{};

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_picked.isEmpty ? 'Send from vault' : '${_picked.length} selected'),
          bottom: const TabBar(isScrollable: true, tabs: [
            Tab(text: 'Images'),
            Tab(text: 'Videos'),
            Tab(text: 'Documents'),
            Tab(text: 'Links'),
          ]),
        ),
        body: FutureBuilder<List<GalleryItem>>(
          future: _items,
          builder: (_, snap) {
            if (snap.hasError) return Center(child: Text('Couldn’t open the vault: ${snap.error}'));
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            List<GalleryItem> of(String type) =>
                [for (final i in snap.data!) if (i.type == type) i];
            return TabBarView(children: [
              _grid(of('image')),
              _grid(of('video')),
              _list(of('document'), Icons.description_outlined),
              _list(of('link'), Icons.link),
            ]);
          },
        ),
        floatingActionButton: _picked.isEmpty
            ? null
            : FloatingActionButton.extended(
                onPressed: () => Navigator.of(context).pop(_picked.values.toList()),
                icon: const Icon(Icons.send),
                label: const Text('Send'),
              ),
      ),
    );
  }

  void _toggle(GalleryItem i) =>
      setState(() => _picked.containsKey(i.id) ? _picked.remove(i.id) : _picked[i.id] = i);

  static const _empty = Center(child: Text('Nothing here yet.', style: TextStyle(color: Colors.grey)));

  Widget _grid(List<GalleryItem> items) {
    if (items.isEmpty) return _empty;
    return GridView.builder(
      padding: const EdgeInsets.all(4),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3, mainAxisSpacing: 4, crossAxisSpacing: 4),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final item = items[i];
        final on = _picked.containsKey(item.id);
        return GestureDetector(
          key: ValueKey(item.id),
          onTap: () => _toggle(item),
          child: Stack(fit: StackFit.expand, children: [
            VaultThumb(item: item, repo: widget.repo),
            if (on) Container(color: Colors.black45),
            if (on)
              const Positioned(
                  right: 6, top: 6, child: Icon(Icons.check_circle, color: Colors.tealAccent)),
          ]),
        );
      },
    );
  }

  Widget _list(List<GalleryItem> items, IconData icon) {
    if (items.isEmpty) return _empty;
    return ListView.builder(
      itemCount: items.length,
      itemBuilder: (_, i) => CheckboxListTile(
        value: _picked.containsKey(items[i].id),
        onChanged: (_) => _toggle(items[i]),
        secondary: Icon(icon),
        title: Text(items[i].name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

/// Grid thumbnail: decrypts image bytes (downscaled) in memory; videos show a placeholder.
class VaultThumb extends StatefulWidget {
  const VaultThumb({super.key, required this.item, required this.repo});
  final GalleryItem item;
  final GalleryRepository repo;
  @override
  State<VaultThumb> createState() => _VaultThumbState();
}

class _VaultThumbState extends State<VaultThumb> {
  late final Future<Uint8List>? _bytes =
      widget.item.isVideo ? null : widget.repo.bytes(widget.item);

  Widget _tile(IconData icon) => Container(
        color: Colors.grey.shade900,
        child: Center(child: Icon(icon, size: 36, color: Colors.white54)),
      );

  @override
  Widget build(BuildContext context) {
    if (_bytes == null) return _tile(Icons.play_circle_outline);
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (_, snap) {
        if (snap.hasError) return _tile(Icons.broken_image_outlined);
        if (!snap.hasData) return Container(color: Colors.grey.shade900);
        return Image.memory(snap.data!,
            fit: BoxFit.cover,
            cacheWidth: 300,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => _tile(Icons.broken_image_outlined));
      },
    );
  }
}
