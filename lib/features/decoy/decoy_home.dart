import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'add_task_screen.dart';
import 'categories_controller.dart';
import 'home_dashboard.dart';
import 'tasks_controller.dart';
import 'today_tasks_screen.dart';
import 'todo_profile.dart';
import 'todo_settings_screen.dart';

/// The decoy "My Todo" app. A polished, working task manager; the hidden messenger is opened
/// by entering the secret code into the Add-task Name field.
class DecoyHome extends StatefulWidget {
  const DecoyHome({super.key});
  @override
  State<DecoyHome> createState() => _DecoyHomeState();
}

class _DecoyHomeState extends State<DecoyHome> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    TasksController.instance.ensureLoaded();
    CategoriesController.instance.ensureLoaded();
    TodoProfile.instance.ensureLoaded();
  }

  void _go(int i) => setState(() => _index = i);

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeDashboard(onViewTasks: () => _go(1)),
      const TodayTasksScreen(),
      const _Simple(title: 'Documents', icon: Icons.description_outlined),
      const TodoSettingsScreen(),
    ];

    return Theme(
      data: AppTheme.light(),
      child: Builder(
        builder: (context) => Scaffold(
          extendBody: true,
          body: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFFF3F0FF), Color(0xFFFDFDFF)],
              ),
            ),
            child: IndexedStack(index: _index, children: pages),
          ),
          floatingActionButton: FloatingActionButton(
            backgroundColor: const Color(0xFF7C4DFF),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AddTaskScreen()),
            ),
            child: const Icon(Icons.add, color: Colors.white),
          ),
          floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
          bottomNavigationBar: BottomAppBar(
            shape: const CircularNotchedRectangle(),
            notchMargin: 8,
            color: const Color(0xFFEDE9FE),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _navIcon(Icons.home_rounded, 0),
                _navIcon(Icons.calendar_month_rounded, 1),
                const SizedBox(width: 40),
                _navIcon(Icons.description_rounded, 2),
                _navIcon(Icons.settings_rounded, 3),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _navIcon(IconData icon, int i) => IconButton(
        icon: Icon(icon, color: _index == i ? const Color(0xFF7C4DFF) : Colors.grey),
        onPressed: () => _go(i),
      );
}

class _Simple extends StatelessWidget {
  const _Simple({required this.title, required this.icon});
  final String title;
  final IconData icon;
  @override
  Widget build(BuildContext context) => SafeArea(
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 18, color: Colors.grey)),
          ]),
        ),
      );
}
