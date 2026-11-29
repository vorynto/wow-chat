import 'package:flutter/material.dart';

/// A user-created task category. Stored locally only (never uploaded), so it's readable and
/// visible only to this user on this device.
class Category {
  Category({required this.id, required this.name, required this.colorValue, required this.iconKey});
  final String id;
  String name;
  int colorValue;
  String iconKey;

  Color get color => Color(colorValue);
  IconData get icon => kCategoryIcons[iconKey] ?? Icons.label_rounded;

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'color': colorValue, 'icon': iconKey};
  factory Category.fromJson(Map<String, dynamic> j) => Category(
        id: j['id'] as String,
        name: j['name'] as String,
        colorValue: j['color'] as int? ?? 0xFF7C4DFF,
        iconKey: j['icon'] as String? ?? 'label',
      );
}

/// Serializable icon choices (IconData itself can't be stored).
const kCategoryIcons = <String, IconData>{
  'label': Icons.label_rounded,
  'work': Icons.work_rounded,
  'person': Icons.person_rounded,
  'book': Icons.menu_book_rounded,
  'health': Icons.favorite_rounded,
  'shopping': Icons.shopping_bag_rounded,
  'home': Icons.home_rounded,
  'fitness': Icons.fitness_center_rounded,
  'travel': Icons.flight_rounded,
  'money': Icons.payments_rounded,
  'star': Icons.star_rounded,
  'code': Icons.code_rounded,
};

const kCategoryColors = <int>[
  0xFF7C4DFF, 0xFFEC4899, 0xFFF59E0B, 0xFF10B981,
  0xFF3B82F6, 0xFFEF4444, 0xFF14B8A6, 0xFF8B5CF6,
];
