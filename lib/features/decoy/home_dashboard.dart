import 'package:flutter/material.dart';

import 'dart:typed_data';

import 'categories_controller.dart';
import 'category_model.dart';
import 'task_model.dart';
import 'tasks_controller.dart';
import 'todo_profile.dart';

class HomeDashboard extends StatelessWidget {
  const HomeDashboard({super.key, required this.onViewTasks});
  final VoidCallback onViewTasks;

  @override
  Widget build(BuildContext context) {
    final c = TasksController.instance;
    return SafeArea(
      bottom: false,
      child: ValueListenableBuilder<List<TaskItem>>(
        valueListenable: c.tasks,
        builder: (_, all, __) {
          final inProgress = all.where((t) => t.status == TaskStatus.inProgress).toList();
          final pct = (c.todayProgress() * 100).round();
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
            children: [
              Row(children: [
                ValueListenableBuilder<Uint8List?>(
                  valueListenable: TodoProfile.instance.avatar,
                  builder: (_, bytes, __) => CircleAvatar(
                    radius: 26,
                    backgroundColor: const Color(0xFFEDE9FE),
                    backgroundImage: bytes == null ? null : MemoryImage(bytes),
                    child: bytes == null
                        ? const Icon(Icons.person, color: Color(0xFF7C4DFF))
                        : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ValueListenableBuilder<String>(
                    valueListenable: TodoProfile.instance.name,
                    builder: (_, name, __) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name.isEmpty ? 'Hello!' : 'Hello, $name',
                            style: const TextStyle(color: Colors.grey)),
                        const Text('My Todo', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ),
                const Icon(Icons.notifications_none_rounded, size: 28),
              ]),
              const SizedBox(height: 20),

              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: const Color(0xFF7C4DFF), borderRadius: BorderRadius.circular(24)),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(all.isEmpty ? 'No tasks yet.\nTap + to add one.' : "Your today's task\nalmost done!",
                          style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 16),
                      FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF7C4DFF)),
                        onPressed: onViewTasks,
                        child: const Text('View Task'),
                      ),
                    ]),
                  ),
                  SizedBox(
                    width: 84, height: 84,
                    child: Stack(alignment: Alignment.center, children: [
                      SizedBox(width: 84, height: 84, child: CircularProgressIndicator(
                        value: pct / 100, strokeWidth: 7,
                        backgroundColor: Colors.white24, valueColor: const AlwaysStoppedAnimation(Colors.white))),
                      Text('$pct%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    ]),
                  ),
                ]),
              ),
              const SizedBox(height: 24),

              _sectionTitle('In Progress', inProgress.length),
              const SizedBox(height: 12),
              SizedBox(
                height: 120,
                child: inProgress.isEmpty
                    ? const Center(child: Text('Nothing in progress', style: TextStyle(color: Colors.grey)))
                    : ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: inProgress.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 14),
                        itemBuilder: (_, i) => _InProgressCard(task: inProgress[i]),
                      ),
              ),
              const SizedBox(height: 24),

              ValueListenableBuilder<List<Category>>(
                valueListenable: CategoriesController.instance.categories,
                builder: (_, cats, __) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionTitle('Categories', cats.length),
                    const SizedBox(height: 12),
                    if (cats.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('No categories yet. Create one when adding a task.',
                            style: TextStyle(color: Colors.grey)),
                      )
                    else
                      for (final g in cats) _GroupRow(category: g),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionTitle(String s, int n) => Row(children: [
        Text(s, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(color: const Color(0xFFEDE9FE), borderRadius: BorderRadius.circular(20)),
          child: Text('$n', style: const TextStyle(color: Color(0xFF7C4DFF), fontWeight: FontWeight.bold)),
        ),
      ]);
}

class _InProgressCard extends StatelessWidget {
  const _InProgressCard({required this.task});
  final TaskItem task;
  @override
  Widget build(BuildContext context) {
    final cat = CategoriesController.instance.byName(task.group);
    final color = cat?.color ?? const Color(0xFF7C4DFF);
    return Container(
      width: 230,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(18)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(task.group, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        const SizedBox(height: 6),
        Text(task.title, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const Spacer(),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(
            value: task.status.progress, minHeight: 6,
            backgroundColor: Colors.white, valueColor: AlwaysStoppedAnimation(color)),
        ),
      ]),
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({required this.category});
  final Category category;
  @override
  Widget build(BuildContext context) {
    final c = TasksController.instance;
    final count = c.countForGroup(category.name);
    final prog = c.groupProgress(category.name);
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: Row(children: [
        Container(
          width: 48, height: 48,
          decoration: BoxDecoration(color: category.color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(14)),
          child: Icon(category.icon, color: category.color),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(category.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            Text('$count Tasks', style: const TextStyle(color: Colors.grey)),
          ]),
        ),
        SizedBox(
          width: 52, height: 52,
          child: Stack(alignment: Alignment.center, children: [
            SizedBox(width: 52, height: 52, child: CircularProgressIndicator(
              value: prog, strokeWidth: 5,
              backgroundColor: category.color.withValues(alpha: 0.15),
              valueColor: AlwaysStoppedAnimation(category.color))),
            Text('${(prog * 100).round()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          ]),
        ),
      ]),
    );
  }
}
