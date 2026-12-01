import 'package:flutter/foundation.dart';

import '../../core/notifications/reminder_service.dart';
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
    final grew = _materializeRecurring();
    _rescheduleAll();
    if (grew) await _store.save(tasks.value);
  }

  Future<void> add(TaskItem t) async {
    if (t.recurrence != Recurrence.none) t.seriesId = t.id; // this task seeds the series
    tasks.value = [...tasks.value, t];
    _scheduleReminder(t);
    _materializeRecurring();
    await _store.save(tasks.value);
  }

  Future<void> setStatus(TaskItem t, TaskStatus s) async {
    t.status = s;
    tasks.value = [...tasks.value];
    _scheduleReminder(t); // completing a task cancels its reminder
    await _store.save(tasks.value);
  }

  /// Persist edits to an existing task (its fields were mutated in place). Pass the task so its
  /// reminder is rescheduled and any recurrence change is applied.
  Future<void> update([TaskItem? changed]) async {
    if (changed != null) {
      if (changed.recurrence != Recurrence.none) {
        changed.seriesId ??= changed.id; // enabling recurrence makes it a series seed
      }
      _scheduleReminder(changed);
    }
    _materializeRecurring();
    tasks.value = [...tasks.value];
    await _store.save(tasks.value);
  }

  Future<void> remove(TaskItem t) async {
    ReminderService.instance.cancel(t.id);
    tasks.value = tasks.value.where((x) => x.id != t.id).toList();
    await _store.save(tasks.value);
  }

  /// Turn a recurring series off: the seed stops generating new occurrences. Existing
  /// occurrences are kept.
  Future<void> stopRecurrence(TaskItem seed) async {
    seed.recurrence = Recurrence.none;
    tasks.value = [...tasks.value];
    await _store.save(tasks.value);
  }

  // ───────────────────────── recurrence ─────────────────────────

  static DateTime _advance(DateTime d, Recurrence r) => switch (r) {
        Recurrence.daily => DateTime(d.year, d.month, d.day + 1, d.hour, d.minute),
        Recurrence.weekly => DateTime(d.year, d.month, d.day + 7, d.hour, d.minute),
        Recurrence.monthly => DateTime(d.year, d.month + 1, d.day, d.hour, d.minute),
        Recurrence.none => d,
      };

  /// Fill in occurrences of each recurring series up to the end of today. Returns true if any
  /// were added. Generated occurrences are ordinary one-off tasks tagged with the series id.
  bool _materializeRecurring() {
    final now = DateTime.now();
    final until = DateTime(now.year, now.month, now.day, 23, 59, 59);
    final list = [...tasks.value];
    var changed = false;

    final seeds = list.where((t) => t.recurrence != Recurrence.none).toList();
    for (final seed in seeds) {
      final seriesId = seed.seriesId ??= seed.id;
      final occ = list.where((t) => (t.seriesId ?? t.id) == seriesId).toList();
      var latest = occ
          .map((t) => t.startDate)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      final span = seed.endDate.difference(seed.startDate);

      var next = _advance(latest, seed.recurrence);
      var guard = 0;
      while (!next.isAfter(until) && guard < 500) {
        final occId = '${DateTime.now().microsecondsSinceEpoch}_$guard';
        final t = TaskItem(
          id: occId,
          title: seed.title,
          group: seed.group,
          description: seed.description,
          status: TaskStatus.todo,
          startDate: next,
          endDate: next.add(span),
          startTime: seed.startTime,
          endTime: seed.endTime,
          reminder: seed.reminder,
          recurrence: Recurrence.none, // occurrences are concrete, not seeds
          seriesId: seriesId,
        );
        list.add(t);
        _scheduleReminder(t);
        changed = true;
        latest = next;
        next = _advance(next, seed.recurrence);
        guard++;
      }
    }
    if (changed) tasks.value = list;
    return changed;
  }

  // ───────────────────────── reminders ─────────────────────────

  void _scheduleReminder(TaskItem t) {
    final at = t.reminderAt;
    if (at != null && t.status != TaskStatus.done) {
      ReminderService.instance.schedule(
        taskId: t.id,
        title: t.title.isEmpty ? 'Task reminder' : t.title,
        body: t.group,
        when: at,
      );
    } else {
      ReminderService.instance.cancel(t.id);
    }
  }

  void _rescheduleAll() {
    for (final t in tasks.value) {
      _scheduleReminder(t);
    }
  }

  // ───────────────────────── derived helpers ─────────────────────────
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
