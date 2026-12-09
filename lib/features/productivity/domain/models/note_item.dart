/// Model representing a personal note or memo.
class NoteItem {
  final String id;
  final String title;
  final String content;
  final int createdAtEpochMs;
  final int updatedAtEpochMs;

  const NoteItem({
    required this.id,
    required this.title,
    required this.content,
    required this.createdAtEpochMs,
    required this.updatedAtEpochMs,
  });

  NoteItem copyWith({
    String? id,
    String? title,
    String? content,
    int? createdAtEpochMs,
    int? updatedAtEpochMs,
  }) {
    return NoteItem(
      id: id ?? this.id,
      title: title ?? this.title,
      content: content ?? this.content,
      createdAtEpochMs: createdAtEpochMs ?? this.createdAtEpochMs,
      updatedAtEpochMs: updatedAtEpochMs ?? this.updatedAtEpochMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'content': content,
      'createdAtEpochMs': createdAtEpochMs,
      'updatedAtEpochMs': updatedAtEpochMs,
    };
  }

  factory NoteItem.fromJson(Map<String, dynamic> json) {
    return NoteItem(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      content: json['content'] as String? ?? '',
      createdAtEpochMs: (json['createdAtEpochMs'] as num?)?.toInt() ?? 0,
      updatedAtEpochMs: (json['updatedAtEpochMs'] as num?)?.toInt() ?? 0,
    );
  }
}
