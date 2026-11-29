import 'package:flutter/material.dart';

import 'task_model.dart';
import 'tasks_controller.dart';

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
              // Header
              Row(children: [
                const CircleAvatar(radius: 26, backgroundColor: Color(0xFFEDE9FE),
                    child: Icon(Icons.person, color: Color(0xFF7C4DFF))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
                    Text('Hello!', style: TextStyle(color: Colors.grey)),
                    Text('My Todo', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                  ]),
                ),
                const Icon(Icons.notifications_none_rounded, size: 28),
              ]),
              const SizedBox(height: 20),

              // Today progress card
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: const Color(0xFF7C4DFF),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text("Your today's task\nalmost done!",
                          style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 16),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white, foregroundColor: const Color(0xFF7C4DFF)),
                        onPressed: onViewTasks,
                        child: const Text('View Task'),
                      ),
                    ]),
                  ),
                  SizedBox(
                    width: 84, height: 84,
                    child: Stack(alignment: Alignment.center, children: [
                      SizedBox(
                        width: 84, height: 84,
                        child: CircularProgressIndicator(
                          value: pct / 100, strokeWidth: 7,
                          backgroundColor: Colors.white24,
                          valueColor: const AlwaysStoppedAnimation(Colors.white),
                        ),
                      ),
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

              _sectionTitle('Task Groups', kTaskGroups.length),
              const SizedBox(height: 12),
              for (final g in kTaskGroups) _GroupRow(group: g),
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
    final g = groupByName(task.group);
    return Container(
      width: 230,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: g.color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(18),
      ),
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
            backgroundColor: Colors.white, valueColor: AlwaysStoppedAnimation(g.color),
          ),
        ),
      ]),
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({required this.group});
  final TaskGroup group;
  @override
  Widget build(BuildContext context) {
    final c = TasksController.instance;
    final count = c.countForGroup(group.name);
    final prog = c.groupProgress(group.name);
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
          decoration: BoxDecoration(color: group.color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(14)),
          child: Icon(group.icon, color: group.color),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(group.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            Text('$count Tasks', style: const TextStyle(color: Colors.grey)),
          ]),
        ),
        SizedBox(
          width: 52, height: 52,
          child: Stack(alignment: Alignment.center, children: [
            SizedBox(
              width: 52, height: 52,
              child: CircularProgressIndicator(
                value: prog, strokeWidth: 5,
                backgroundColor: group.color.withValues(alpha: 0.15),
                valueColor: AlwaysStoppedAnimation(group.color),
              ),
            ),
            Text('${(prog * 100).round()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          ]),
        ),
      ]),
    );
  }
}
