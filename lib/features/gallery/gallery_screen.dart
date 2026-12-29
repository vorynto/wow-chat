import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../core/backup/backup_service.dart';
import '../../core/providers.dart';
import '../../core/storage/app_lock.dart';
import 'device_media_picker.dart';
import 'device_media_service.dart';
import 'gallery_repository.dart';
import 'vault_importer.dart';
import 'vault_send.dart';

/// The private Vault: encrypted photos, videos, documents and links. Kept on-device,
/// with an encrypted backup only the user's password can open.
/// Media shared in chats is mirrored here automatically (never written to the phone gallery),
/// and the user can also hide items from their phone gallery by importing them.
class GalleryScreen extends ConsumerStatefulWidget {
  const GalleryScreen({super.key});
  @override
  ConsumerState<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends ConsumerState<GalleryScreen> {
  GalleryRepository get _repo => ref.read(galleryRepositoryProvider);
  final _media = DeviceMediaService();

  final _backup = BackupService.instance;
  final _importer = VaultImporter.instance;

  @override
  void initState() {
    super.initState();
    _backup.vaultRevision.addListener(_refresh);
    // Pick up anything a reinstall, another device or an interrupted sync left outstanding.
    _backup.syncVault();
  }

  @override
  void dispose() {
    _backup.vaultRevision.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _unlock() async {
    final pw = TextEditingController();
    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore your vault'),
        content: TextField(
          controller: pw,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Login password'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, pw.text), child: const Text('Restore')),
        ],
      ),
    );
    if (entered == null || entered.isEmpty) return;
    String? problem;
    try {
      if (!await _backup.unlockWithPassword(entered)) {
        problem = 'That password doesn’t open your backup. If you changed your password recently, try the old one.';
      }
    } catch (_) {
      problem = 'Couldn’t reach the server. Check your connection and try again.';
    }
    if (problem != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  /// One line above the tabs saying where the backup stands; hidden when all is well.
  Widget _banner() => ValueListenableBuilder<VaultSyncStatus>(
        valueListenable: _backup.vaultStatus,
        builder: (_, s, __) {
          final (String text, String? action, VoidCallback? onTap) = switch (s) {
            VaultSyncStatus(locked: true) => (
                'Backup is locked on this phone. Enter your password to restore your vault.',
                'Unlock',
                _unlock,
              ),
            VaultSyncStatus(running: true, total: > 0) => (
                'Syncing vault… ${s.done} of ${s.total}',
                null,
                null,
              ),
            VaultSyncStatus(offline: true) => (
                'Couldn’t check your vault backup.',
                'Retry',
                _backup.syncVault,
              ),
            VaultSyncStatus(failed: > 0) => (
                '${s.failed} item${s.failed == 1 ? '' : 's'} couldn’t be synced. '
                    'Items not backed up are lost if you uninstall.',
                'Retry',
                _backup.syncVault,
              ),
            _ => ('', null, null),
          };
          if (text.isEmpty) return const SizedBox.shrink();
          return Material(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(children: [
                Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
                if (action != null) TextButton(onPressed: onTap, child: Text(action)),
              ]),
            ),
          );
        },
      );

  Widget _importBanner() => ValueListenableBuilder<VaultImportStatus>(
        valueListenable: _importer.status,
        builder: (_, s, __) {
          if (s.message.isEmpty) return const SizedBox.shrink();
          return Material(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(children: [
                Expanded(child: Text(s.message, style: const TextStyle(fontSize: 13))),
                if (!s.running) TextButton(onPressed: _importer.dismiss, child: const Text('OK')),
              ]),
            ),
          );
        },
      );

  Future<void> _import() async {
    // Read now: `ref` is unusable once this screen is gone, and the import may outlive it.
    final repo = _repo;
    if (!await _media.ensureReadPermission()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Media permission is required to import.')),
        );
      }
      return;
    }
    if (await _media.hasLimitedAccess()) {
      AppLockService.instance.beginExternal();
      try {
        await _media.presentLimitedPicker();
      } finally {
        Future.delayed(const Duration(milliseconds: 700), AppLockService.instance.endExternal);
      }
    }
    final assets = await _media.recentAssets();
    if (!mounted) return;
    final selected = await Navigator.of(context).push<List<AssetEntity>>(
      MaterialPageRoute(builder: (_) => DeviceMediaPicker(assets: assets)),
    );
    if (selected == null || selected.isEmpty) return;

    await _importer.run(
      [
        for (final a in selected)
          VaultImportSource(
            assetId: a.id,
            save: () async {
              final bytes = await a.originBytes;
              if (bytes == null || bytes.isEmpty) throw StateError('original not readable');
              final title = await a.titleAsync;
              await repo.importBytes(
                name: title.isEmpty ? '${a.id}.bin' : title,
                bytes: bytes,
                type: a.type == AssetType.video ? 'video' : 'image',
              );
            },
          ),
      ],
      mayDelete: _mayDeleteOriginals,
      deleteOriginals: _media.deleteOriginals,
      onSaved: () => _backup.vaultRevision.value++,
    );
  }

  /// Ask for file access only while the vault is on screen. From the background the system
  /// settings page can't open, and the app-lock hold would never be released.
  Future<bool> _mayDeleteOriginals() async {
    final onScreen =
        mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!onScreen) return _media.hasAllFilesAccess();
    AppLockService.instance.beginExternal();
    try {
      return await _media.requestAllFilesAccess();
    } finally {
      Future.delayed(const Duration(milliseconds: 700), AppLockService.instance.endExternal);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Vault'),
          bottom: const TabBar(
            isScrollable: true,
            tabs: [
              Tab(text: 'Images'),
              Tab(text: 'Videos'),
              Tab(text: 'Documents'),
              Tab(text: 'Links'),
            ],
          ),
        ),
        body: Column(children: [
          _importBanner(),
          _banner(),
          Expanded(
            child: TabBarView(
              // Not const, and no changing keys: a rebuild re-reads the list but keeps showing
              // the current items (and scroll position) until the new list is in.
              children: [
                _MediaGrid(repo: _repo, type: 'image', onChanged: _refresh),
                _MediaGrid(repo: _repo, type: 'video', onChanged: _refresh),
                _DocList(repo: _repo, onChanged: _refresh),
                _LinkList(repo: _repo, onChanged: _refresh),
              ],
            ),
          ),
        ]),
        floatingActionButton: ValueListenableBuilder<VaultImportStatus>(
          valueListenable: _importer.status,
          builder: (_, s, __) => FloatingActionButton(
            onPressed: s.running ? null : _import,
            child: s.running
                ? const SizedBox(
                    height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add_photo_alternate),
          ),
        ),
      ),
    );
  }
}

/// Long-press menu for any vault item: send it to a chat, or delete it.
Future<void> _itemMenu(
    BuildContext context, WidgetRef ref, GalleryRepository repo, GalleryItem item,
    VoidCallback onChanged) async {
  final choice = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.send),
          title: const Text('Send in chat'),
          onTap: () => Navigator.pop(ctx, 'send'),
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Delete'),
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
      ]),
    ),
  );
  if (!context.mounted) return;
  if (choice == 'send') {
    await shareVaultItem(context, ref, item);
  } else if (choice == 'delete' && await _confirmDelete(context, item)) {
    await repo.delete(item);
    onChanged();
  }
}

Future<bool> _confirmDelete(BuildContext context, GalleryItem item) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Delete from vault?'),
      content: Text('“${item.name}” will be permanently removed from the vault.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ),
  );
  return ok == true;
}

class _MediaGrid extends ConsumerWidget {
  const _MediaGrid({required this.repo, required this.type, required this.onChanged});
  final GalleryRepository repo;
  final String type;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<List<GalleryItem>>(
      future: repo.list(type: type),
      builder: (_, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final items = snap.data!;
        if (items.isEmpty) {
          return Center(child: Text('No ${type}s yet.', style: const TextStyle(color: Colors.grey)));
        }
        return GridView.builder(
          padding: const EdgeInsets.all(4),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3, mainAxisSpacing: 4, crossAxisSpacing: 4),
          itemCount: items.length,
          itemBuilder: (_, i) {
            final item = items[i];
            return GestureDetector(
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => _Viewer(item: item, repo: repo))),
              onLongPress: () => _itemMenu(context, ref, repo, item, onChanged),
              child: VaultThumb(key: ValueKey(item.id), item: item, repo: repo),
            );
          },
        );
      },
    );
  }
}

class _DocList extends ConsumerWidget {
  const _DocList({required this.repo, required this.onChanged});
  final GalleryRepository repo;
  final VoidCallback onChanged;

  Future<void> _open(BuildContext context, GalleryItem item) async {
    try {
      final path = await repo.decryptToTemp(item);
      AppLockService.instance.suppressNextLeave();
      await OpenFilex.open(path);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Open failed: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<List<GalleryItem>>(
      future: repo.list(type: 'document'),
      builder: (_, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final items = snap.data!;
        if (items.isEmpty) {
          return const Center(child: Text('No documents yet.', style: TextStyle(color: Colors.grey)));
        }
        return ListView.separated(
          itemCount: items.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final item = items[i];
            return ListTile(
              leading: const CircleAvatar(child: Icon(Icons.description_outlined)),
              title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${(item.size / 1024).toStringAsFixed(0)} KB'),
              onTap: () => _open(context, item),
              onLongPress: () => _itemMenu(context, ref, repo, item, onChanged),
            );
          },
        );
      },
    );
  }
}

class _LinkList extends ConsumerWidget {
  const _LinkList({required this.repo, required this.onChanged});
  final GalleryRepository repo;
  final VoidCallback onChanged;

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url.startsWith(RegExp(r'https?://')) ? url : 'https://$url');
    if (uri == null) return;
    AppLockService.instance.suppressNextLeave();
    try { await launchUrl(uri, mode: LaunchMode.externalApplication); } catch (_) {}
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<List<GalleryItem>>(
      future: repo.list(type: 'link'),
      builder: (_, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final items = snap.data!;
        if (items.isEmpty) {
          return const Center(child: Text('No links yet.', style: TextStyle(color: Colors.grey)));
        }
        return ListView.separated(
          itemCount: items.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final item = items[i];
            final hasThumb = item.path.isNotEmpty && item.keymat.isNotEmpty;
            return ListTile(
              leading: hasThumb
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 48, height: 48,
                        child: FutureBuilder<Uint8List>(
                          future: repo.bytes(item),
                          builder: (_, s) => s.hasData
                              ? Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true)
                              : Container(color: Colors.grey.shade800),
                        ),
                      ),
                    )
                  : const CircleAvatar(child: Icon(Icons.link)),
              title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(item.url ?? '', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Colors.grey)),
              onTap: () => _open(item.url ?? item.name),
              onLongPress: () => _itemMenu(context, ref, repo, item, onChanged),
            );
          },
        );
      },
    );
  }
}

/// Full-screen viewer: zoomable image or in-app video player.
class _Viewer extends ConsumerStatefulWidget {
  const _Viewer({required this.item, required this.repo});
  final GalleryItem item;
  final GalleryRepository repo;
  @override
  ConsumerState<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends ConsumerState<_Viewer> {
  VideoPlayerController? _video;
  String? _tempPath;

  @override
  void initState() {
    super.initState();
    if (widget.item.isVideo) _initVideo();
  }

  Future<void> _initVideo() async {
    _tempPath = await widget.repo.decryptToTemp(widget.item);
    final c = VideoPlayerController.file(File(_tempPath!));
    await c.initialize();
    await c.setLooping(true);
    await c.play();
    if (mounted) setState(() => _video = c);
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
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, title: Text(widget.item.name), actions: [
        IconButton(
          icon: const Icon(Icons.send),
          tooltip: 'Send in chat',
          onPressed: () => shareVaultItem(context, ref, widget.item),
        ),
      ]),
      body: Center(
        child: widget.item.isVideo
            ? (_video == null
                ? const CircularProgressIndicator()
                : AspectRatio(aspectRatio: _video!.value.aspectRatio, child: VideoPlayer(_video!)))
            : FutureBuilder<Uint8List>(
                future: widget.repo.bytes(widget.item),
                builder: (_, snap) => snap.hasData
                    ? InteractiveViewer(child: Image.memory(snap.data!))
                    : const CircularProgressIndicator(),
              ),
      ),
    );
  }
}
