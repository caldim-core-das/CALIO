/// Model representing a scheduled or pending reminder.
class ReminderItem {
  final String id;
  final String title;
  final int? dueTimeEpochMs;
  final bool isCompleted;
  final int createdAtEpochMs;

  const ReminderItem({
    required this.id,
    required this.title,
    this.dueTimeEpochMs,
    this.isCompleted = false,
    required this.createdAtEpochMs,
  });

  ReminderItem copyWith({
    String? id,
    String? title,
    int? dueTimeEpochMs,
    bool? isCompleted,
    int? createdAtEpochMs,
  }) {
    return ReminderItem(
      id: id ?? this.id,
      title: title ?? this.title,
      dueTimeEpochMs: dueTimeEpochMs ?? this.dueTimeEpochMs,
      isCompleted: isCompleted ?? this.isCompleted,
      createdAtEpochMs: createdAtEpochMs ?? this.createdAtEpochMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'dueTimeEpochMs': dueTimeEpochMs,
      'isCompleted': isCompleted,
      'createdAtEpochMs': createdAtEpochMs,
    };
  }

  factory ReminderItem.fromJson(Map<String, dynamic> json) {
    return ReminderItem(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      dueTimeEpochMs: (json['dueTimeEpochMs'] as num?)?.toInt(),
      isCompleted: json['isCompleted'] as bool? ?? false,
      createdAtEpochMs: (json['createdAtEpochMs'] as num?)?.toInt() ?? 0,
    );
  }
}
