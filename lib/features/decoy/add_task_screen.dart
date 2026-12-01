import 'package:flutter/material.dart';

import '../../core/storage/access_code.dart';
import '../../core/storage/wipe_service.dart';
import '../onboarding/welcome_screen.dart';
import 'categories_controller.dart';
import 'category_model.dart';
import 'task_model.dart';
import 'tasks_controller.dart';
import 'vault_shell.dart';

/// Add-task form (styled like the reference "Add Project"). The Name field doubles as the
/// hidden entry: typing the secret code opens the vault; the panic code wipes everything.
class AddTaskScreen extends StatefulWidget {
  const AddTaskScreen({super.key, this.edit, this.initialTitle});
  /// When set, the form edits this existing task instead of creating a new one.
  final TaskItem? edit;
  /// Prefill the task name (e.g. from the quick "New task" popup).
  final String? initialTitle;
  @override
  State<AddTaskScreen> createState() => _AddTaskScreenState();
}

class _AddTaskScreenState extends State<AddTaskScreen> {
  final _name = TextEditingController();
  final _desc = TextEditingController();
  Category? _group;
  DateTime _start = DateTime.now();
  DateTime _end = DateTime.now().add(const Duration(days: 1));
  TimeOfDay? _startTime;
  TimeOfDay? _endTime;
  TaskStatus _status = TaskStatus.todo;
  bool _reminder = false;
  Recurrence _recurrence = Recurrence.none;
  bool _busy = false;

  bool get _editing => widget.edit != null;

  @override
  void initState() {
    super.initState();
    final e = widget.edit;
    if (e == null && (widget.initialTitle ?? '').isNotEmpty) {
      _name.text = widget.initialTitle!;
    }
    if (e != null) {
      _name.text = e.title;
      _desc.text = e.description;
      _start = e.startDate;
      _end = e.endDate;
      _startTime = _parseTime(e.startTime);
      _endTime = _parseTime(e.endTime);
      _status = e.status;
      _reminder = e.reminder;
      _recurrence = e.recurrence;
    }
    CategoriesController.instance.ensureLoaded().then((_) {
      if (!mounted) return;
      final cats = CategoriesController.instance.categories.value;
      setState(() {
        if (e != null) {
          _group = CategoriesController.instance.byName(e.group) ?? (cats.isNotEmpty ? cats.first : null);
        } else {
          _group = cats.isNotEmpty ? cats.first : null;
        }
      });
    });
  }

  TimeOfDay? _parseTime(String? s) {
    if (s == null || !s.contains(':')) return null;
    final p = s.split(':');
    return TimeOfDay(hour: int.tryParse(p[0]) ?? 0, minute: int.tryParse(p[1]) ?? 0);
  }

  Future<void> _newCategory() async {
    final nameC = TextEditingController();
    int color = kCategoryColors.first;
    String icon = kCategoryIcons.keys.first;
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('New category'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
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
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (created == true && nameC.text.trim().isNotEmpty) {
      final cat = await CategoriesController.instance.add(nameC.text.trim(), color, icon);
      if (mounted) setState(() => _group = cat);
    }
  }

  String _fmtDate(DateTime d) {
    const m = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${d.day.toString().padLeft(2, '0')} ${m[d.month - 1]}, ${d.year}';
  }

  String? _fmtTime(TimeOfDay? t) =>
      t == null ? null : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    setState(() => _busy = true);

    // When editing an existing task, the Name is just the task title — no hidden entry.
    if (_editing) {
      final e = widget.edit!;
      e.title = name;
      e.group = _group?.name ?? e.group;
      e.description = _desc.text.trim();
      e.status = _status;
      e.startDate = _start;
      e.endDate = _end;
      e.startTime = _fmtTime(_startTime);
      e.endTime = _fmtTime(_endTime);
      e.reminder = _reminder;
      e.recurrence = _recurrence;
      await TasksController.instance.update(e);
      if (mounted) Navigator.of(context).pop();
      return;
    }

    // Hidden entry via the Name field — nothing visible hints these exist.
    // "start" opens the one-time setup (set/replace the secret code, then account).
    if (name.toLowerCase() == 'start') {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const WelcomeScreen()),
      );
      return;
    }
    if (await AccessCodeService.instance.verifyPanic(name)) {
      await WipeService.wipeEverything();
      if (mounted) Navigator.of(context).pop(); // behave like a cancelled add
      return;
    }
    if (await AccessCodeService.instance.verify(name)) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const VaultShell()));
      return;
    }

    if (_group == null) {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pick or create a category first.')));
      return;
    }

    await TasksController.instance.add(TaskItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: name,
      group: _group!.name,
      description: _desc.text.trim(),
      status: _status,
      startDate: _start,
      endDate: _end,
      startTime: _fmtTime(_startTime),
      endTime: _fmtTime(_endTime),
      reminder: _reminder,
      recurrence: _recurrence,
    ));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _pickDate(bool start) async {
    final d = await showDatePicker(
      context: context,
      initialDate: start ? _start : _end,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (d != null) setState(() => start ? _start = d : _end = d);
  }

  Future<void> _pickTime(bool start) async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.now());
    if (t != null) setState(() => start ? _startTime = t : _endTime = t);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_editing ? 'Edit Task' : 'Add Task'), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ValueListenableBuilder<List<Category>>(
            valueListenable: CategoriesController.instance.categories,
            builder: (_, cats, __) => _card(
              child: Row(children: [
                Expanded(
                  child: cats.isEmpty
                      ? const Text('No categories yet', style: TextStyle(color: Colors.grey))
                      : DropdownButtonHideUnderline(
                          child: DropdownButton<Category>(
                            value: cats.contains(_group) ? _group : null,
                            isExpanded: true,
                            hint: const Text('Select category'),
                            items: [
                              for (final g in cats)
                                DropdownMenuItem(
                                  value: g,
                                  child: Row(children: [
                                    _iconBox(g.icon, g.color),
                                    const SizedBox(width: 12),
                                    Text(g.name),
                                  ]),
                                ),
                            ],
                            onChanged: (g) => setState(() => _group = g ?? _group),
                          ),
                        ),
                ),
                TextButton.icon(
                  onPressed: _newCategory,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('New'),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          _card(child: TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: 'Task Name', border: InputBorder.none),
          )),
          const SizedBox(height: 12),
          _card(child: TextField(
            controller: _desc,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Description', border: InputBorder.none),
          )),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: _pickerCard(Icons.event, 'Start Date', _fmtDate(_start), () => _pickDate(true))),
            const SizedBox(width: 12),
            Expanded(child: _pickerCard(Icons.event_available, 'End Date', _fmtDate(_end), () => _pickDate(false))),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: _pickerCard(Icons.schedule, 'Start Time', _fmtTime(_startTime) ?? '--:--', () => _pickTime(true))),
            const SizedBox(width: 12),
            Expanded(child: _pickerCard(Icons.schedule_outlined, 'End Time', _fmtTime(_endTime) ?? '--:--', () => _pickTime(false))),
          ]),
          const SizedBox(height: 12),
          _card(child: Row(children: [
            const Text('Status'),
            const Spacer(),
            DropdownButton<TaskStatus>(
              value: _status,
              underline: const SizedBox.shrink(),
              items: [
                for (final s in TaskStatus.values)
                  DropdownMenuItem(value: s, child: Text(s.label)),
              ],
              onChanged: (s) => setState(() => _status = s ?? _status),
            ),
          ])),
          const SizedBox(height: 12),
          _card(child: Row(children: [
            const Icon(Icons.alarm, size: 22, color: Color(0xFF7C4DFF)),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Reminder', style: TextStyle(fontWeight: FontWeight.w600)),
                Text('Alarm at the start date & time', style: TextStyle(fontSize: 11, color: Colors.grey)),
              ]),
            ),
            Switch(value: _reminder, onChanged: (v) => setState(() => _reminder = v)),
          ])),
          const SizedBox(height: 12),
          _card(child: Row(children: [
            const Icon(Icons.repeat, size: 22, color: Color(0xFF7C4DFF)),
            const SizedBox(width: 10),
            const Text('Repeat'),
            const Spacer(),
            DropdownButton<Recurrence>(
              value: _recurrence,
              underline: const SizedBox.shrink(),
              items: [
                for (final r in Recurrence.values)
                  DropdownMenuItem(value: r, child: Text(r.label)),
              ],
              onChanged: (r) => setState(() => _recurrence = r ?? _recurrence),
            ),
          ])),
          if (_editing && _recurrence != Recurrence.none)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => setState(() => _recurrence = Recurrence.none),
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('Stop repeating'),
                ),
              ),
            ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_editing ? 'Save changes' : 'Add Task'),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        child: child,
      );

  Widget _pickerCard(IconData icon, String label, String value, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: _card(
          child: Row(children: [
            Icon(icon, size: 22, color: const Color(0xFF7C4DFF)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
            ),
          ]),
        ),
      );

  Widget _iconBox(IconData icon, Color color) => Container(
        width: 36, height: 36,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
        child: Icon(icon, color: color, size: 20),
      );
}
