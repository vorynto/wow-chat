import 'package:flutter/material.dart';

enum TaskStatus { todo, inProgress, done }

enum Recurrence { none, daily, weekly, monthly }

extension RecurrenceX on Recurrence {
  String get label => switch (this) {
        Recurrence.none => 'Does not repeat',
        Recurrence.daily => 'Daily',
        Recurrence.weekly => 'Weekly',
        Recurrence.monthly => 'Monthly',
      };
}

extension TaskStatusX on TaskStatus {
  String get label => switch (this) {
        TaskStatus.todo => 'To-do',
        TaskStatus.inProgress => 'In Progress',
        TaskStatus.done => 'Done',
      };
  double get progress => switch (this) {
        TaskStatus.todo => 0.1,
        TaskStatus.inProgress => 0.5,
        TaskStatus.done => 1.0,
      };
  Color get color => switch (this) {
        TaskStatus.todo => const Color(0xFF3B82F6),
        TaskStatus.inProgress => const Color(0xFFF97316),
        TaskStatus.done => const Color(0xFF7C4DFF),
      };
}

class TaskItem {
  TaskItem({
    required this.id,
    required this.title,
    required this.group,
    this.description = '',
    this.status = TaskStatus.todo,
    required this.startDate,
    required this.endDate,
    this.startTime,
    this.endTime,
    this.reminder = false,
    this.recurrence = Recurrence.none,
    this.seriesId,
  });

  final String id;
  String title;
  String group; // group name
  String description;
  TaskStatus status;
  DateTime startDate;
  DateTime endDate;
  String? startTime; // "HH:mm"
  String? endTime;
  bool reminder; // fire an alarm/reminder at startDate + startTime
  Recurrence recurrence; // repeat cadence (none = one-off)
  String? seriesId; // links generated occurrences to their recurring seed (= seed's id)

  bool get isSeriesSeed => recurrence != Recurrence.none && seriesId == id;

  /// Reminder moment: the task's start date at its start time (defaults to 9:00 if no time).
  DateTime? get reminderAt {
    if (!reminder) return null;
    var h = 9, m = 0;
    final t = startTime;
    if (t != null && t.contains(':')) {
      final p = t.split(':');
      h = int.tryParse(p[0]) ?? 9;
      m = int.tryParse(p[1]) ?? 0;
    }
    return DateTime(startDate.year, startDate.month, startDate.day, h, m);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'group': group,
        'description': description,
        'status': status.name,
        'startDate': startDate.toIso8601String(),
        'endDate': endDate.toIso8601String(),
        'startTime': startTime,
        'endTime': endTime,
        'reminder': reminder,
        'recurrence': recurrence.name,
        'seriesId': seriesId,
      };

  factory TaskItem.fromJson(Map<String, dynamic> j) => TaskItem(
        id: j['id'] as String,
        title: j['title'] as String? ?? '',
        group: j['group'] as String? ?? 'Work',
        description: j['description'] as String? ?? '',
        status: TaskStatus.values.firstWhere(
          (s) => s.name == (j['status'] as String? ?? 'todo'),
          orElse: () => TaskStatus.todo,
        ),
        startDate: DateTime.tryParse(j['startDate'] as String? ?? '') ?? DateTime.now(),
        endDate: DateTime.tryParse(j['endDate'] as String? ?? '') ?? DateTime.now(),
        startTime: j['startTime'] as String?,
        endTime: j['endTime'] as String?,
        reminder: j['reminder'] as bool? ?? false,
        recurrence: Recurrence.values.firstWhere(
          (r) => r.name == (j['recurrence'] as String? ?? 'none'),
          orElse: () => Recurrence.none,
        ),
        seriesId: j['seriesId'] as String?,
      );
}
