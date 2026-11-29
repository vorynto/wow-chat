import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

import 'task_model.dart';

/// Local persistence for the decoy "My Todo" tasks. Plain (non-secret) JSON — the whole point
/// of the decoy is to look like an ordinary, working task app.
class TaskStore {
  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/mytodo_tasks.json');
  }

  Future<List<TaskItem>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return _seed();
      final raw = await f.readAsString();
      return (jsonDecode(raw) as List)
          .map((e) => TaskItem.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return _seed();
    }
  }

  Future<void> save(List<TaskItem> tasks) async {
    final f = await _file();
    await f.writeAsString(jsonEncode(tasks.map((e) => e.toJson()).toList()));
  }

  List<TaskItem> _seed() {
    final now = DateTime.now();
    DateTime d(int addDays) => DateTime(now.year, now.month, now.day + addDays);
    return [
      TaskItem(
        id: '1', title: 'Market Research', group: 'Work', status: TaskStatus.done,
        description: 'Grocery shopping app design', startDate: d(0), endDate: d(0),
        startTime: '10:00', endTime: '11:00',
      ),
      TaskItem(
        id: '2', title: 'Competitive Analysis', group: 'Work', status: TaskStatus.inProgress,
        description: 'Grocery shopping app design', startDate: d(0), endDate: d(1),
        startTime: '12:00', endTime: '13:30',
      ),
      TaskItem(
        id: '3', title: 'Create Low-fidelity Wireframe', group: 'Personal', status: TaskStatus.todo,
        description: 'Uber Eats redesign challenge', startDate: d(0), endDate: d(2),
        startTime: '19:00', endTime: '20:00',
      ),
      TaskItem(
        id: '4', title: 'How to pitch a Design Sprint', group: 'Study', status: TaskStatus.todo,
        description: 'About design sprint', startDate: d(0), endDate: d(3),
        startTime: '21:00', endTime: '22:00',
      ),
      TaskItem(
        id: '5', title: 'Morning run', group: 'Health', status: TaskStatus.done,
        description: '5km', startDate: d(0), endDate: d(0), startTime: '06:30', endTime: '07:15',
      ),
    ];
  }
}
