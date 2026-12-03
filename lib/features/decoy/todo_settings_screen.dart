import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'categories_controller.dart';
import 'category_model.dart';
import 'todo_profile.dart';

/// "Todo settings" — the decoy app's settings surface (replaces the old Team tab). Lets the
/// user set a profile photo + name and manage their task categories. All local.
class TodoSettingsScreen extends StatefulWidget {
  const TodoSettingsScreen({super.key});
  @override
  State<TodoSettingsScreen> createState() => _TodoSettingsScreenState();
}

class _TodoSettingsScreenState extends State<TodoSettingsScreen> {
  @override
  void initState() {
    super.initState();
    TodoProfile.instance.ensureLoaded();
    CategoriesController.instance.ensureLoaded();
  }

  Future<void> _pickPhoto() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    final bytes = res?.files.first.bytes;
    if (bytes != null) await TodoProfile.instance.setAvatar(Uint8List.fromList(bytes));
  }

  Future<void> _editName() async {
    final c = TextEditingController(text: TodoProfile.instance.name.value);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your name'),
        content: TextField(controller: c, autofocus: true,
            decoration: const InputDecoration(hintText: 'Enter your name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (v != null) await TodoProfile.instance.setName(v);
  }

  Future<void> _categoryDialog({Category? edit}) async {
    final nameC = TextEditingController(text: edit?.name ?? '');
    int color = edit?.colorValue ?? kCategoryColors.first;
    String icon = edit?.iconKey ?? kCategoryIcons.keys.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(edit == null ? 'New category' : 'Edit category'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: nameC, decoration: const InputDecoration(labelText: 'Name')),
              const SizedBox(height: 14),
              Align(alignment: Alignment.centerLeft, child: Text('Color', style: Theme.of(ctx).textTheme.bodySmall)),
              Wrap(spacing: 8, children: [
                for (final cl in kCategoryColors)
                  GestureDetector(
                    onTap: () => setD(() => color = cl),
                    child: CircleAvatar(
                      radius: 14, backgroundColor: Color(cl),
                      child: color == cl ? const Icon(Icons.check, size: 16, color: Colors.white) : null),
                  ),
              ]),
              const SizedBox(height: 14),
              Align(alignment: Alignment.centerLeft, child: Text('Icon', style: Theme.of(ctx).textTheme.bodySmall)),
              Wrap(spacing: 8, children: [
                for (final entry in kCategoryIcons.entries)
                  GestureDetector(
                    onTap: () => setD(() => icon = entry.key),
                    child: CircleAvatar(
                      radius: 16,
                      backgroundColor: icon == entry.key ? Color(color).withValues(alpha: 0.2) : Colors.black12,
                      child: Icon(entry.value, size: 18, color: Color(color))),
                  ),
              ]),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true && nameC.text.trim().isNotEmpty) {
      final ctrl = CategoriesController.instance;
      if (edit == null) {
        await ctrl.add(nameC.text.trim(), color, icon);
      } else {
        await ctrl.update(edit, name: nameC.text.trim(), colorValue: color, iconKey: icon);
      }
    }
  }

  Future<void> _deleteCategory(Category c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${c.name}"?'),
        content: const Text('Tasks keep their label but this category is removed from the list.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) await CategoriesController.instance.remove(c);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text('Todo settings'),
        backgroundColor: Colors.transparent,
        foregroundColor: Theme.of(context).brightness == Brightness.dark
            ? Colors.white
            : const Color(0xFF4B3B8F),
        centerTitle: true,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
          children: [
            // Profile card.
            _card(
              child: Row(children: [
                GestureDetector(
                  onTap: _pickPhoto,
                  child: ValueListenableBuilder<Uint8List?>(
                    valueListenable: TodoProfile.instance.avatar,
                    builder: (_, bytes, __) => CircleAvatar(
                      radius: 32,
                      backgroundColor: const Color(0xFFEDE9FE),
                      backgroundImage: bytes == null ? null : MemoryImage(bytes),
                      child: bytes == null
                          ? const Icon(Icons.add_a_photo_outlined, color: Color(0xFF7C4DFF))
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: ValueListenableBuilder<String>(
                    valueListenable: TodoProfile.instance.name,
                    builder: (_, name, __) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name.isEmpty ? 'Set your name' : name,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        const Text('Tap the photo to change it',
                            style: TextStyle(fontSize: 12, color: Colors.grey)),
                      ],
                    ),
                  ),
                ),
                IconButton(onPressed: _editName, icon: const Icon(Icons.edit_outlined)),
              ]),
            ),
            const SizedBox(height: 20),

            // Appearance.
            _card(
              child: ValueListenableBuilder<bool>(
                valueListenable: TodoProfile.instance.darkMode,
                builder: (_, dark, __) => Row(children: [
                  Icon(dark ? Icons.dark_mode : Icons.light_mode, color: const Color(0xFF7C4DFF)),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Dark mode', style: TextStyle(fontWeight: FontWeight.w600))),
                  Switch(value: dark, onChanged: (v) => TodoProfile.instance.setDarkMode(v)),
                ]),
              ),
            ),
            const SizedBox(height: 20),

            Row(children: [
              Expanded(
                child: Text('Categories',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).brightness == Brightness.dark
                            ? Colors.white
                            : const Color(0xFF4B3B8F))),
              ),
              TextButton.icon(
                onPressed: () => _categoryDialog(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('New'),
              ),
            ]),
            const SizedBox(height: 4),
            ValueListenableBuilder<List<Category>>(
              valueListenable: CategoriesController.instance.categories,
              builder: (_, cats, __) {
                if (cats.isEmpty) {
                  return _card(
                    child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('No categories yet. Tap "New" to add one.',
                          style: TextStyle(color: Colors.grey)),
                    ),
                  );
                }
                return Column(
                  children: [
                    for (final c in cats)
                      _card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Row(children: [
                          CircleAvatar(
                            radius: 18,
                            backgroundColor: c.color.withValues(alpha: 0.15),
                            child: Icon(c.icon, color: c.color, size: 18),
                          ),
                          const SizedBox(width: 14),
                          Expanded(child: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600))),
                          IconButton(
                            onPressed: () => _categoryDialog(edit: c),
                            icon: const Icon(Icons.edit_outlined, size: 20),
                          ),
                          IconButton(
                            onPressed: () => _deleteCategory(c),
                            icon: const Icon(Icons.delete_outline, size: 20, color: Colors.redAccent),
                          ),
                        ]),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 20),
            _card(
              child: Row(children: const [
                Icon(Icons.info_outline, color: Colors.grey),
                SizedBox(width: 12),
                Expanded(child: Text('My Todo • v1', style: TextStyle(color: Colors.grey))),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? margin}) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: margin,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: dark ? Theme.of(context).colorScheme.surfaceContainerHighest : Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.2 : 0.05), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: child,
    );
  }
}
