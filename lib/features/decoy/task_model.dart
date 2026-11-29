import 'package:flutter/material.dart';

enum TaskStatus { todo, inProgress, done }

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

/// A task category with its own color + icon (matches the reference's "Task Groups").
class TaskGroup {
  const TaskGroup(this.name, this.color, this.icon);
  final String name;
  final Color color;
  final IconData icon;
}

const kTaskGroups = <TaskGroup>[
  TaskGroup('Work', Color(0xFFEC4899), Icons.work_rounded),
  TaskGroup('Personal', Color(0xFF7C4DFF), Icons.person_rounded),
  TaskGroup('Study', Color(0xFFF59E0B), Icons.menu_book_rounded),
  TaskGroup('Health', Color(0xFF10B981), Icons.favorite_rounded),
  TaskGroup('Shopping', Color(0xFF3B82F6), Icons.shopping_bag_rounded),
];

TaskGroup groupByName(String name) =>
    kTaskGroups.firstWhere((g) => g.name == name, orElse: () => kTaskGroups.first);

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
      );
}
