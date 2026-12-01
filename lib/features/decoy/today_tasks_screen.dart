import 'package:flutter/material.dart';

import 'add_task_screen.dart';
import 'categories_controller.dart';
import 'task_model.dart';
import 'tasks_controller.dart';

class TodayTasksScreen extends StatefulWidget {
  const TodayTasksScreen({super.key});
  @override
  State<TodayTasksScreen> createState() => _TodayTasksScreenState();
}

class _TodayTasksScreenState extends State<TodayTasksScreen> {
  DateTime _selected = DateTime.now();
  int _filter = 0; // 0 All, 1 To-do, 2 In Progress, 3 Completed

  static const _months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  static const _wd = ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];

  List<TaskItem> _filtered(List<TaskItem> all) {
    var list = TasksController.instance.forDay(_selected);
    switch (_filter) {
      case 1: list = list.where((t) => t.status == TaskStatus.todo).toList(); break;
      case 2: list = list.where((t) => t.status == TaskStatus.inProgress).toList(); break;
      case 3: list = list.where((t) => t.status == TaskStatus.done).toList(); break;
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final days = List.generate(7, (i) => DateTime(today.year, today.month, today.day - 2 + i));
    return Scaffold(
      appBar: AppBar(title: const Text("Today's Tasks"), centerTitle: true),
      body: Column(
        children: [
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: days.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final d = days[i];
                final sel = d.day == _selected.day && d.month == _selected.month;
                return GestureDetector(
                  onTap: () => setState(() => _selected = d),
                  child: Container(
                    width: 64,
                    decoration: BoxDecoration(
                      color: sel ? const Color(0xFF7C4DFF) : Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 4))],
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text(_months[d.month - 1], style: TextStyle(fontSize: 12, color: sel ? Colors.white70 : Colors.grey)),
                      const SizedBox(height: 2),
                      Text('${d.day}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: sel ? Colors.white : null)),
                      const SizedBox(height: 2),
                      Text(_wd[d.weekday - 1], style: TextStyle(fontSize: 12, color: sel ? Colors.white70 : Colors.grey)),
                    ]),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final (i, label) in ['All','To do','In Progress','Completed'].indexed)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _filter == i,
                      onSelected: (_) => setState(() => _filter = i),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ValueListenableBuilder<List<TaskItem>>(
              valueListenable: TasksController.instance.tasks,
              builder: (_, all, __) {
                final list = _filtered(all);
                if (list.isEmpty) {
                  return const Center(child: Text('No tasks for this day.'));
                }
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: list.length,
                  itemBuilder: (_, i) => _TaskCard(task: list[i]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  const _TaskCard({required this.task});
  final TaskItem task;

  void _actions(BuildContext context) {
    final done = task.status == TaskStatus.done;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(done ? Icons.remove_done : Icons.check_circle_outline),
            title: Text(done ? 'Mark as not done' : 'Mark as completed'),
            onTap: () { Navigator.pop(ctx); TasksController.instance.setStatus(task, done ? TaskStatus.todo : TaskStatus.done); },
          ),
          if (task.status != TaskStatus.inProgress)
            ListTile(
              leading: const Icon(Icons.timelapse),
              title: const Text('Mark as in progress'),
              onTap: () { Navigator.pop(ctx); TasksController.instance.setStatus(task, TaskStatus.inProgress); },
            ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Edit task'),
            onTap: () {
              Navigator.pop(ctx);
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => AddTaskScreen(edit: task)));
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
            title: const Text('Delete task'),
            onTap: () { Navigator.pop(ctx); TasksController.instance.remove(task); },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cat = CategoriesController.instance.byName(task.group);
    final gColor = cat?.color ?? const Color(0xFF7C4DFF);
    final gIcon = cat?.icon ?? Icons.label_rounded;
    final done = task.status == TaskStatus.done;
    return Dismissible(
      key: ValueKey(task.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(color: Colors.red.shade400, borderRadius: BorderRadius.circular(18)),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      onDismissed: (_) => TasksController.instance.remove(task),
      child: GestureDetector(
        onTap: () => _actions(context),
        child: Container(
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 12, offset: const Offset(0, 4))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(task.description.isEmpty ? task.group : task.description,
                  style: const TextStyle(fontSize: 12, color: Colors.grey))),
              Container(
                width: 36, height: 36,
                decoration: BoxDecoration(color: gColor.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
                child: Icon(gIcon, color: gColor, size: 18),
              ),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              GestureDetector(
                onTap: () => TasksController.instance.setStatus(task, done ? TaskStatus.todo : TaskStatus.done),
                child: Icon(done ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: done ? const Color(0xFF7C4DFF) : Colors.grey),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(task.title, style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700,
                    decoration: done ? TextDecoration.lineThrough : null,
                    color: done ? Colors.grey : null)),
              ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              const Icon(Icons.schedule, size: 16, color: Color(0xFF7C4DFF)),
              const SizedBox(width: 6),
              Text(task.startTime ?? '--:--', style: const TextStyle(color: Colors.grey)),
              if (task.reminder) ...[
                const SizedBox(width: 8),
                const Icon(Icons.alarm, size: 15, color: Color(0xFF7C4DFF)),
              ],
              if (task.recurrence != Recurrence.none || task.seriesId != null) ...[
                const SizedBox(width: 6),
                const Icon(Icons.repeat, size: 15, color: Color(0xFF7C4DFF)),
              ],
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: task.status.color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(20)),
                child: Text(task.status.label, style: TextStyle(color: task.status.color, fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
