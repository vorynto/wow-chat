import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';

import '../../core/providers.dart';
import '../../core/storage/app_lock.dart';
import 'profile_repository.dart';

/// A circular avatar for [userId]. Shows the stored profile picture when there is one, and a
/// fallback (the initial of [fallbackLabel], else a person icon) otherwise. Rebuilds when any
/// avatar changes in the session (e.g. after the user sets their own).
class UserAvatar extends ConsumerWidget {
  const UserAvatar({
    super.key,
    required this.userId,
    this.radius = 20,
    this.fallbackLabel,
    this.isGroup = false,
  });

  final String userId;
  final double radius;
  final String? fallbackLabel;
  final bool isGroup;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(profileRepositoryProvider);
    return ValueListenableBuilder<int>(
      valueListenable: ProfileRepository.avatarRev,
      builder: (context, _, __) => FutureBuilder<String>(
        future: repo.avatarFor(userId),
        builder: (context, snap) {
          final bytes = ProfileRepository.decode(snap.data);
          if (bytes != null) {
            return CircleAvatar(radius: radius, backgroundImage: MemoryImage(bytes));
          }
          return _fallback(context);
        },
      ),
    );
  }

  Widget _fallback(BuildContext context) {
    final label = fallbackLabel?.replaceAll('@', '').trim() ?? '';
    final scheme = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: radius,
      backgroundColor: scheme.primary.withValues(alpha: 0.25),
      child: isGroup
          ? Icon(Icons.group, size: radius)
          : (label.isEmpty
              ? Icon(Icons.person, size: radius)
              : Text(label.substring(0, 1).toUpperCase(),
                  style: TextStyle(fontSize: radius * 0.9, fontWeight: FontWeight.w600))),
    );
  }
}

/// Let the user pick an image and store it as their profile picture. Returns true on success,
/// false if they cancelled, and throws on a real failure.
Future<bool> pickAndSetAvatar(WidgetRef ref) async {
  AppLockService.instance.suppressNextLeave();
  final res = await FilePicker.platform.pickFiles(
    type: FileType.image,
    withData: true,
  );
  if (res == null || res.files.isEmpty) return false;
  final bytes = res.files.first.bytes;
  if (bytes == null) return false;
  await ref.read(profileRepositoryProvider).setMyAvatar(Uint8List.fromList(bytes));
  return true;
}
