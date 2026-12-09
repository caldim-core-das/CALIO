/// Model representing a to-do task item.
class TaskItem {
  final String id;
  final String title;
  final bool isCompleted;
  final String priority; // 'low', 'medium', 'high'
  final int createdAtEpochMs;

  const TaskItem({
    required this.id,
    required this.title,
    this.isCompleted = false,
    this.priority = 'medium',
    required this.createdAtEpochMs,
  });

  TaskItem copyWith({
    String? id,
    String? title,
    bool? isCompleted,
    String? priority,
    int? createdAtEpochMs,
  }) {
    return TaskItem(
      id: id ?? this.id,
      title: title ?? this.title,
      isCompleted: isCompleted ?? this.isCompleted,
      priority: priority ?? this.priority,
      createdAtEpochMs: createdAtEpochMs ?? this.createdAtEpochMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'isCompleted': isCompleted,
      'priority': priority,
      'createdAtEpochMs': createdAtEpochMs,
    };
  }

  factory TaskItem.fromJson(Map<String, dynamic> json) {
    return TaskItem(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      isCompleted: json['isCompleted'] as bool? ?? false,
      priority: json['priority'] as String? ?? 'medium',
      createdAtEpochMs: (json['createdAtEpochMs'] as num?)?.toInt() ?? 0,
    );
  }
}
