import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// The decoy "My Todo" user profile: a display name and an optional avatar. Purely local and
/// cosmetic — it has nothing to do with the hidden chat account, so the to-do app looks like a
/// normal personal task app even before (or without) any secret setup.
class TodoProfile {
  TodoProfile._();
  static final instance = TodoProfile._();

  final name = ValueNotifier<String>('');
  final avatar = ValueNotifier<Uint8List?>(null); // decoded PNG bytes, or null
  final darkMode = ValueNotifier<bool>(false); // To-Do app dark theme
  bool _loaded = false;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/mytodo_profile.json');
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        name.value = j['name'] as String? ?? '';
        darkMode.value = j['dark'] as bool? ?? false;
        final b64 = j['avatar'] as String?;
        avatar.value = (b64 == null || b64.isEmpty) ? null : base64.decode(b64);
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode({
        'name': name.value,
        'dark': darkMode.value,
        'avatar': avatar.value == null ? '' : base64.encode(avatar.value!),
      }));
    } catch (_) {}
  }

  Future<void> setDarkMode(bool v) async {
    darkMode.value = v;
    await _save();
  }

  Future<void> setName(String v) async {
    name.value = v.trim();
    await _save();
  }

  /// Downscale picked image bytes to a small PNG (dart:ui only, no extra dependency) and store.
  Future<void> setAvatar(Uint8List raw) async {
    try {
      final codec = await ui.instantiateImageCodec(raw, targetWidth: 256);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      if (data != null) {
        avatar.value = data.buffer.asUint8List();
        await _save();
      }
    } catch (_) {}
  }

  Future<void> clearAvatar() async {
    avatar.value = null;
    await _save();
  }
}
