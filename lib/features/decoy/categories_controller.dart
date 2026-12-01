import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' hide Category;
import 'package:path_provider/path_provider.dart';

import 'category_model.dart';

/// Local, per-user task categories. Starts empty — the user creates their own.
class CategoriesController {
  CategoriesController._();
  static final instance = CategoriesController._();

  final categories = ValueNotifier<List<Category>>([]);
  bool _loaded = false;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/mytodo_categories.json');
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    try {
      final f = await _file();
      if (await f.exists()) {
        categories.value = (jsonDecode(await f.readAsString()) as List)
            .map((e) => Category.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    } catch (_) {}
    _loaded = true;
  }

  Future<void> _save() async {
    final f = await _file();
    await f.writeAsString(jsonEncode(categories.value.map((e) => e.toJson()).toList()));
  }

  Future<Category> add(String name, int colorValue, String iconKey) async {
    final c = Category(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      colorValue: colorValue,
      iconKey: iconKey,
    );
    categories.value = [...categories.value, c];
    await _save();
    return c;
  }

  Future<void> update(Category c, {String? name, int? colorValue, String? iconKey}) async {
    c.name = name ?? c.name;
    c.colorValue = colorValue ?? c.colorValue;
    c.iconKey = iconKey ?? c.iconKey;
    categories.value = [...categories.value];
    await _save();
  }

  Future<void> remove(Category c) async {
    categories.value = categories.value.where((x) => x.id != c.id).toList();
    await _save();
  }

  Category? byName(String name) {
    for (final c in categories.value) {
      if (c.name == name) return c;
    }
    return null;
  }
}
