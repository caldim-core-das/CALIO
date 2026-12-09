import 'package:flutter/material.dart';
import '../../../../core/services/conversation_service.dart';
import '../../../../core/theme/app_theme.dart';

/// Minimal, professional conversation screen displaying previously completed messages.
///
/// UI Design:
/// - Matches existing dark theme and lavender accent (#D0BCFF).
/// - Displays messages newest first.
/// - Clean message list with readable text and subtle timestamps.
/// - Zero unnecessary buttons, cards, search, filters, or extra menu options.
class ConversationHistoryScreen extends StatefulWidget {
  final ConversationService? service;

  const ConversationHistoryScreen({super.key, this.service});

  @override
  State<ConversationHistoryScreen> createState() =>
      _ConversationHistoryScreenState();
}

class _ConversationHistoryScreenState
    extends State<ConversationHistoryScreen> {
  late final ConversationService _service;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? ConversationService.instance;
    _isLoading = !_service.isLoaded;
    if (_isLoading) {
      _loadData();
    }
  }

  Future<void> _loadData() async {
    await _service.loadConversations();
    if (mounted) {
      setState(() {
        _isLoading = false;
      });
    }
  }

  String _formatTimestamp(DateTime dt) {
    final DateTime now = DateTime.now();
    final bool isToday =
        dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final DateTime yesterday = now.subtract(const Duration(days: 1));
    final bool isYesterday = dt.year == yesterday.year &&
        dt.month == yesterday.month &&
        dt.day == yesterday.day;

    final int hour = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
    final String minute = dt.minute.toString().padLeft(2, '0');
    final String period = dt.hour >= 12 ? 'PM' : 'AM';
    final String timeStr = '$hour:$minute $period';

    if (isToday) {
      return 'Today, $timeStr';
    } else if (isYesterday) {
      return 'Yesterday, $timeStr';
    } else {
      const List<String> months = <String>[
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      return '${months[dt.month - 1]} ${dt.day}, $timeStr';
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Conversation',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'New Thread',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: () => _service.createThread(),
          ),
          ListenableBuilder(
            listenable: _service,
            builder: (BuildContext context, Widget? _) {
              final List<ConversationThread> threads = _service.threads;
              if (threads.isEmpty) return const SizedBox.shrink();
              return PopupMenuButton<String>(
                tooltip: 'Threads & Clear',
                icon: const Icon(Icons.more_vert),
                onSelected: (String value) async {
                  if (value == '__clear_all__') {
                    await _service.clearAllConversations();
                  } else if (value.startsWith('delete:')) {
                    await _service.deleteThread(value.substring(7));
                  } else {
                    await _service.switchThread(value);
                  }
                },
                itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                  ...threads.map((ConversationThread t) => PopupMenuItem<String>(
                        value: t.id,
                        child: Row(
                          children: [
                            Icon(
                              t.id == _service.activeThreadId
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_off,
                              size: 16,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      )),
                  const PopupMenuDivider(),
                  const PopupMenuItem<String>(
                    value: '__clear_all__',
                    child: Text('Clear all conversations'),
                  ),
                ],
              );
            },
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1.0),
          child: Divider(
            height: 1.0,
            color: colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator.adaptive())
          : ListenableBuilder(
              listenable: _service,
              builder: (BuildContext context, Widget? child) {
                final List<ConversationItem> items = _service.conversations;

                if (items.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 48,
                            color: colorScheme.outline.withValues(alpha: 0.4),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'No conversations yet',
                            style: textTheme.titleMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Completed voice commands will appear here.',
                            textAlign: TextAlign.center,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.outline,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  itemCount: items.length,
                  separatorBuilder: (BuildContext context, int index) =>
                      const SizedBox(height: 10),
                  itemBuilder: (BuildContext context, int index) {
                    final ConversationItem item = items[index];
                    return GlassSurfaceCard(
                      padding: const EdgeInsets.all(16),
                      borderRadius: BorderRadius.circular(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                margin: const EdgeInsets.only(top: 2, right: 10),
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: colorScheme.primary.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  Icons.person_outline_rounded,
                                  size: 14,
                                  color: colorScheme.primary,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  item.text,
                                  style: textTheme.bodyLarge?.copyWith(
                                    color: colorScheme.onSurface,
                                    fontWeight: FontWeight.w500,
                                    height: 1.45,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Delete message',
                                icon: Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                  color: colorScheme.outline,
                                ),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                onPressed: () => _service.deleteMessage(item.id),
                              ),
                            ],
                          ),
                          if (item.actionSummary != null &&
                              item.actionSummary!.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: colorScheme.surface.withValues(alpha: 0.6),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: colorScheme.outlineVariant.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    item.actionStatus == 'success'
                                        ? Icons.check_circle_outline_rounded
                                        : (item.actionStatus == 'clarificationRequired'
                                            ? Icons.help_outline_rounded
                                            : Icons.error_outline_rounded),
                                    size: 15,
                                    color: item.actionStatus == 'success'
                                        ? AppTheme.emeraldSuccess
                                        : (item.actionStatus == 'clarificationRequired'
                                            ? AppTheme.amberWarning
                                            : colorScheme.error),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      item.actionSummary!,
                                      style: textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                        height: 1.45,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Container(
                                width: 5,
                                height: 5,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: colorScheme.primary,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                _formatTimestamp(item.timestamp),
                                style: textTheme.labelSmall?.copyWith(
                                  color: colorScheme.outline,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}
