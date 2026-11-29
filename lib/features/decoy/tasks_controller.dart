import 'package:flutter/foundation.dart';

import 'task_model.dart';
import 'task_store.dart';

/// Shared, in-memory task state for the decoy app, persisted via [TaskStore].
class TasksController {
  TasksController._();
  static final instance = TasksController._();

  final _store = TaskStore();
  final tasks = ValueNotifier<List<TaskItem>>([]);
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    tasks.value = await _store.load();
    _loaded = true;
  }

  Future<void> add(TaskItem t) async {
    tasks.value = [...tasks.value, t];
    await _store.save(tasks.value);
  }

  Future<void> setStatus(TaskItem t, TaskStatus s) async {
    t.status = s;
    tasks.value = [...tasks.value];
    await _store.save(tasks.value);
  }

  /// Persist edits to an existing task (its fields were mutated in place).
  Future<void> update() async {
    tasks.value = [...tasks.value];
    await _store.save(tasks.value);
  }

  Future<void> remove(TaskItem t) async {
    tasks.value = tasks.value.where((x) => x.id != t.id).toList();
    await _store.save(tasks.value);
  }

  // Derived helpers.
  List<TaskItem> forDay(DateTime day) {
    bool sameOrWithin(TaskItem t) {
      final d = DateTime(day.year, day.month, day.day);
      final s = DateTime(t.startDate.year, t.startDate.month, t.startDate.day);
      final e = DateTime(t.endDate.year, t.endDate.month, t.endDate.day);
      return !d.isBefore(s) && !d.isAfter(e);
    }
    return tasks.value.where(sameOrWithin).toList();
  }

  int countForGroup(String group) => tasks.value.where((t) => t.group == group).length;

  double groupProgress(String group) {
    final g = tasks.value.where((t) => t.group == group).toList();
    if (g.isEmpty) return 0;
    final done = g.where((t) => t.status == TaskStatus.done).length;
    return done / g.length;
  }

  double todayProgress() {
    final t = forDay(DateTime.now());
    if (t.isEmpty) return 0;
    return t.where((x) => x.status == TaskStatus.done).length / t.length;
  }
}
