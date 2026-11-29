import 'package:flutter/material.dart';

import '../../core/storage/access_code.dart';
import '../../core/storage/wipe_service.dart';
import '../onboarding/welcome_screen.dart';
import 'task_model.dart';
import 'tasks_controller.dart';
import 'vault_shell.dart';

/// Add-task form (styled like the reference "Add Project"). The Name field doubles as the
/// hidden entry: typing the secret code opens the vault; the panic code wipes everything.
class AddTaskScreen extends StatefulWidget {
  const AddTaskScreen({super.key});
  @override
  State<AddTaskScreen> createState() => _AddTaskScreenState();
}

class _AddTaskScreenState extends State<AddTaskScreen> {
  final _name = TextEditingController();
  final _desc = TextEditingController();
  TaskGroup _group = kTaskGroups.first;
  DateTime _start = DateTime.now();
  DateTime _end = DateTime.now().add(const Duration(days: 1));
  TimeOfDay? _startTime;
  TimeOfDay? _endTime;
  TaskStatus _status = TaskStatus.todo;
  bool _busy = false;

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

    // Hidden entry via the Name field — nothing visible hints these exist.
    // "start" opens the one-time setup (set/replace the secret code, then account).
    if (name.toLowerCase() == 'start') {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => WelcomeScreen(
          onFinished: () => Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const VaultShell()),
          ),
        ),
      ));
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

    await TasksController.instance.add(TaskItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: name,
      group: _group.name,
      description: _desc.text.trim(),
      status: _status,
      startDate: _start,
      endDate: _end,
      startTime: _fmtTime(_startTime),
      endTime: _fmtTime(_endTime),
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
      appBar: AppBar(title: const Text('Add Task'), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _card(child: DropdownButtonHideUnderline(
            child: DropdownButton<TaskGroup>(
              value: _group,
              isExpanded: true,
              items: [
                for (final g in kTaskGroups)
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
          )),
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
          const SizedBox(height: 28),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Add Task'),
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
