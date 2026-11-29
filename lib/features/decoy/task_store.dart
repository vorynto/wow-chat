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
      if (!await f.exists()) return [];
      final raw = await f.readAsString();
      return (jsonDecode(raw) as List)
          .map((e) => TaskItem.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> save(List<TaskItem> tasks) async {
    final f = await _file();
    await f.writeAsString(jsonEncode(tasks.map((e) => e.toJson()).toList()));
  }
}
