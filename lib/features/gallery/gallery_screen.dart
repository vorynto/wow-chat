import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../core/providers.dart';
import '../../core/storage/app_lock.dart';
import 'device_media_picker.dart';
import 'device_media_service.dart';
import 'gallery_repository.dart';

/// The private Vault: encrypted photos, videos, documents and links, stored only on-device.
/// Media shared in chats is mirrored here automatically (never written to the phone gallery),
/// and the user can also hide items from their phone gallery by importing them.
class GalleryScreen extends ConsumerStatefulWidget {
  const GalleryScreen({super.key});
  @override
  ConsumerState<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends ConsumerState<GalleryScreen> {
  int _reload = 0;
  bool _importing = false;

  GalleryRepository get _repo => ref.read(galleryRepositoryProvider);
  final _media = DeviceMediaService();

  void _refresh() => setState(() => _reload++);

  Future<void> _import() async {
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

    setState(() => _importing = true);
    try {
      AppLockService.instance.beginExternal();
      bool canDelete;
      try {
        canDelete = await _media.requestAllFilesAccess();
      } finally {
        Future.delayed(const Duration(milliseconds: 700), AppLockService.instance.endExternal);
      }
      final importedIds = <String>[];
      for (final a in selected) {
        final bytes = await a.originBytes;
        if (bytes == null) continue;
        final title = await a.titleAsync;
        await _repo.importBytes(
          name: title.isEmpty ? '${a.id}.bin' : title,
          bytes: bytes,
          type: a.type == AssetType.video ? 'video' : 'image',
        );
        importedIds.add(a.id);
      }
      if (canDelete) await _media.deleteOriginals(importedIds);
      _refresh();
      if (mounted && !canDelete) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Imported. Enable "All files access" in settings to auto-delete originals.'),
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Import failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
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
        body: TabBarView(
          children: [
            _MediaGrid(key: ValueKey('img$_reload'), repo: _repo, type: 'image', onChanged: _refresh),
            _MediaGrid(key: ValueKey('vid$_reload'), repo: _repo, type: 'video', onChanged: _refresh),
            _DocList(key: ValueKey('doc$_reload'), repo: _repo, onChanged: _refresh),
            _LinkList(key: ValueKey('lnk$_reload'), repo: _repo, onChanged: _refresh),
          ],
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: _importing ? null : _import,
          child: _importing
              ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.add_photo_alternate),
        ),
      ),
    );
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

class _MediaGrid extends StatelessWidget {
  const _MediaGrid({super.key, required this.repo, required this.type, required this.onChanged});
  final GalleryRepository repo;
  final String type;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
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
              onLongPress: () async {
                if (await _confirmDelete(context, item)) { await repo.delete(item); onChanged(); }
              },
              child: _Thumb(item: item, repo: repo),
            );
          },
        );
      },
    );
  }
}

class _DocList extends StatelessWidget {
  const _DocList({super.key, required this.repo, required this.onChanged});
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
  Widget build(BuildContext context) {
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
              onLongPress: () async {
                if (await _confirmDelete(context, item)) { await repo.delete(item); onChanged(); }
              },
            );
          },
        );
      },
    );
  }
}

class _LinkList extends StatelessWidget {
  const _LinkList({super.key, required this.repo, required this.onChanged});
  final GalleryRepository repo;
  final VoidCallback onChanged;

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url.startsWith(RegExp(r'https?://')) ? url : 'https://$url');
    if (uri == null) return;
    AppLockService.instance.suppressNextLeave();
    try { await launchUrl(uri, mode: LaunchMode.externalApplication); } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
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
              onLongPress: () async {
                if (await _confirmDelete(context, item)) { await repo.delete(item); onChanged(); }
              },
            );
          },
        );
      },
    );
  }
}

/// Grid thumbnail: decrypts image bytes (downscaled) in memory; videos show a placeholder.
class _Thumb extends StatelessWidget {
  const _Thumb({required this.item, required this.repo});
  final GalleryItem item;
  final GalleryRepository repo;

  @override
  Widget build(BuildContext context) {
    if (item.isVideo) {
      return Container(
        color: Colors.grey.shade900,
        child: const Center(child: Icon(Icons.play_circle_outline, size: 36)),
      );
    }
    return FutureBuilder<Uint8List>(
      future: repo.bytes(item),
      builder: (_, snap) {
        if (!snap.hasData) return Container(color: Colors.grey.shade900);
        return Image.memory(snap.data!, fit: BoxFit.cover, cacheWidth: 300, gaplessPlayback: true);
      },
    );
  }
}

/// Full-screen viewer: zoomable image or in-app video player.
class _Viewer extends StatefulWidget {
  const _Viewer({required this.item, required this.repo});
  final GalleryItem item;
  final GalleryRepository repo;
  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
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
      appBar: AppBar(backgroundColor: Colors.black, title: Text(widget.item.name)),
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
