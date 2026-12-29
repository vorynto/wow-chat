import 'package:flutter/foundation.dart';

/// One photo or video the user chose to hide.
class VaultImportSource {
  const VaultImportSource({required this.assetId, required this.save});

  /// Id of the original in the phone gallery.
  final String assetId;

  /// Copies the original into the vault. Throws if it can't be read or stored.
  final Future<void> Function() save;
}

/// Hides phone media in the vault. Lives outside the vault screen on purpose: leaving the app
/// (auto-lock) or switching tabs disposes that screen, and an import must survive both.
class VaultImporter {
  VaultImporter();
  static final instance = VaultImporter();

  final status = ValueNotifier<VaultImportStatus>(const VaultImportStatus());

  /// Save everything first, and only then deal with the originals: asking for file access can
  /// send the user to system settings, and nothing may be lost if they don't come straight back.
  /// An original is only ever deleted after its own copy was stored.
  Future<void> run(
    List<VaultImportSource> sources, {
    required Future<bool> Function() mayDelete,
    required Future<List<String>> Function(List<String> ids) deleteOriginals,
    VoidCallback? onSaved,
  }) async {
    if (status.value.running || sources.isEmpty) return;
    final saved = <String>[];
    var failed = 0;
    for (var i = 0; i < sources.length; i++) {
      status.value = VaultImportStatus(running: true, done: i, total: sources.length);
      try {
        await sources[i].save();
        saved.add(sources[i].assetId);
        onSaved?.call();
      } catch (e) {
        failed++;
        if (kDebugMode) debugPrint('vault import failed: $e');
      }
    }
    // Everything is in the vault now, so a slow permission screen shouldn't look like importing.
    status.value = VaultImportStatus(failed: failed);
    if (saved.isEmpty) return;
    var removed = 0;
    try {
      if (await mayDelete()) removed = (await deleteOriginals(saved)).length;
    } catch (e) {
      if (kDebugMode) debugPrint('deleting originals failed: $e');
    }
    final kept = saved.length - removed;
    // A new import may have started while the permission screen was open; don't overwrite it.
    if (kept > 0 && !status.value.running) {
      status.value = VaultImportStatus(failed: failed, stillInGallery: kept);
    }
  }

  void dismiss() {
    if (!status.value.running) status.value = const VaultImportStatus();
  }
}

/// Progress, then the outcome. The outcome stays until dismissed, so it is still there when the
/// user comes back to the vault after the app locked.
class VaultImportStatus {
  const VaultImportStatus({
    this.running = false,
    this.done = 0,
    this.total = 0,
    this.failed = 0,
    this.stillInGallery = 0,
  });

  final bool running;
  final int done;
  final int total;
  final int failed; // not hidden; the original is untouched
  final int stillInGallery; // hidden, but the original could not be deleted

  String get message {
    if (running) return 'Hiding ${done + 1} of $total…';
    return [
      if (failed > 0)
        '$failed item${failed == 1 ? '' : 's'} couldn’t be hidden. '
            'The original is still in your phone gallery. Please try again.',
      if (stillInGallery > 0)
        '$stillInGallery item${stillInGallery == 1 ? ' is' : 's are'} in your vault but also still in your '
            'phone gallery. Allow “All files access” for this app in Android settings to remove '
            'originals automatically.',
    ].join(' ');
  }
}
