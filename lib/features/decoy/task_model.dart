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
