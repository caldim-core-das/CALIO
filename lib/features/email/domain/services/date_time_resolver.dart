/// Comprehensive date and time resolver for dynamic natural language scheduling,
/// calendar calculations, and contextual time awareness across Jarvis.
class DateTimeResolver {
  static const List<String> _weekdays = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday'
  ];

  static const List<String> _months = <String>[
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December'
  ];

  static String _formatDayOfWeek(DateTime dt) => _weekdays[dt.weekday - 1];

  static String _formatFullDate(DateTime dt) =>
      '${_months[dt.month - 1]} ${dt.day}, ${dt.year}';

  static String formatTime12h([DateTime? dt]) {
    final DateTime target = dt ?? DateTime.now();
    final int hour = target.hour % 12 == 0 ? 12 : target.hour % 12;
    final String minute = target.minute.toString().padLeft(2, '0');
    final String amPm = target.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $amPm';
  }

  /// Returns a rich natural-language summary of the current device time and date,
  /// including day of the week, full date, 12-hour clock time, ISO timestamp, and local timezone name/offset.
  static String formatCurrentDeviceContext([DateTime? referenceTime]) {
    final DateTime now = referenceTime ?? DateTime.now();
    final String dayOfWeek = _formatDayOfWeek(now);
    final String fullDate = _formatFullDate(now);
    final String timeStr = formatTime12h(now);
    final String timeZoneOffset = _formatTimeZoneOffset(now.timeZoneOffset);
    final String timeZoneName = now.timeZoneName;

    return 'Current Device Time: $timeStr $timeZoneName ($dayOfWeek, $fullDate, UTC$timeZoneOffset, ISO=${now.toIso8601String()})';
  }

  /// Formats UTC offset into +/-HH:mm
  static String _formatTimeZoneOffset(Duration offset) {
    final String sign = offset.isNegative ? '-' : '+';
    final int hours = offset.inHours.abs();
    final int minutes = offset.inMinutes.abs() % 60;
    return '$sign${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}';
  }

  /// Dynamically resolves relative date expressions ("today", "tomorrow", "day after tomorrow",
  /// "next Monday", "last Friday", "coming Friday", "in 3 days", "3 days ago", "next week",
  /// "last week", "next month", "last month", "end of this month")
  /// safely handling month-end, year-end, and leap-year transitions.
  static DateTime? resolveRelativeDate(String expression, {DateTime? referenceNow}) {
    final String clean = expression.trim().toLowerCase();
    final DateTime now = referenceNow ?? DateTime.now();

    if (clean.isEmpty) return null;

    // 1. Exact relative day offsets
    if (clean == 'today' || clean == 'this day') {
      return DateTime(now.year, now.month, now.day);
    }
    if (clean == 'tomorrow' || clean == 'next day') {
      return _addDays(now, 1);
    }
    if (clean == 'day after tomorrow') {
      return _addDays(now, 2);
    }
    if (clean == 'yesterday') {
      return _addDays(now, -1);
    }
    if (clean == 'day before yesterday') {
      return _addDays(now, -2);
    }

    // 2. "In X days" / "X days ago" / "after X days"
    final RegExp inDaysRegex = RegExp(r'(?:in|after)\s+(\d+)\s+days?');
    final Match? inDaysMatch = inDaysRegex.firstMatch(clean);
    if (inDaysMatch != null) {
      final int days = int.tryParse(inDaysMatch.group(1) ?? '0') ?? 0;
      return _addDays(now, days);
    }
    final RegExp daysAgoRegex = RegExp(r'(\d+)\s+days?\s+ago');
    final Match? daysAgoMatch = daysAgoRegex.firstMatch(clean);
    if (daysAgoMatch != null) {
      final int days = int.tryParse(daysAgoMatch.group(1) ?? '0') ?? 0;
      return _addDays(now, -days);
    }

    // 3. "Next week" / "Last week" / "Next month" / "Last month"
    if (clean == 'next week') {
      return _addDays(now, 7);
    }
    if (clean == 'last week') {
      return _addDays(now, -7);
    }
    if (clean == 'next month') {
      return _addMonths(now, 1);
    }
    if (clean == 'last month') {
      return _addMonths(now, -1);
    }

    // 4. "Next [DayName]", "Coming [DayName]", "Last [DayName]", "This [DayName]"
    final Map<String, int> dayOfWeekMap = <String, int>{
      'monday': DateTime.monday,
      'tuesday': DateTime.tuesday,
      'wednesday': DateTime.wednesday,
      'thursday': DateTime.thursday,
      'friday': DateTime.friday,
      'saturday': DateTime.saturday,
      'sunday': DateTime.sunday,
    };

    for (final MapEntry<String, int> entry in dayOfWeekMap.entries) {
      if (clean.contains(entry.key)) {
        final int targetDay = entry.value;
        final int currentDay = now.weekday;
        int diff = targetDay - currentDay;

        if (clean.contains('last ${entry.key}')) {
          if (diff >= 0) diff -= 7;
        } else if (clean.contains('next ${entry.key}') || clean.contains('coming ${entry.key}')) {
          if (diff <= 0) diff += 7;
        } else {
          // "this <day>" or bare "<day>"
          if (diff < 0) diff += 7;
        }
        return _addDays(now, diff);
      }
    }

    // 5. "End of month" or "end of this month"
    if (clean.contains('end of this month') || clean.contains('end of month') || clean.contains('month end')) {
      final DateTime nextMonth = DateTime(now.year, now.month + 1, 0);
      return DateTime(nextMonth.year, nextMonth.month, nextMonth.day);
    }

    // 6. "End of year" or "year end"
    if (clean.contains('end of year') || clean.contains('year end')) {
      return DateTime(now.year, 12, 31);
    }

    // 7. Direct ISO date format YYYY-MM-DD
    final RegExp isoDateRegex = RegExp(r'(\d{4})-(\d{1,2})-(\d{1,2})');
    final Match? isoMatch = isoDateRegex.firstMatch(clean);
    if (isoMatch != null) {
      final int y = int.parse(isoMatch.group(1)!);
      final int m = int.parse(isoMatch.group(2)!);
      final int d = int.parse(isoMatch.group(3)!);
      return DateTime(y, m, d);
    }

    return null;
  }

  /// Resolves combined natural-language date + clock time expressions
  /// such as "at 5 PM tomorrow", "next Monday at 10:30 AM", "in 2 hours".
  static DateTime? resolveDateTime(String expression, {DateTime? referenceNow}) {
    final String clean = expression.trim().toLowerCase();
    final DateTime now = referenceNow ?? DateTime.now();
    if (clean.isEmpty) return null;

    final RegExp inHoursRegex = RegExp(r'\bin\s+(\d+)\s+hours?\b');
    final Match? inHoursMatch = inHoursRegex.firstMatch(clean);
    if (inHoursMatch != null) {
      return now.add(Duration(hours: int.parse(inHoursMatch.group(1)!)));
    }

    final RegExp inMinsRegex = RegExp(r'\bin\s+(\d+)\s+minutes?\b');
    final Match? inMinsMatch = inMinsRegex.firstMatch(clean);
    if (inMinsMatch != null) {
      return now.add(Duration(minutes: int.parse(inMinsMatch.group(1)!)));
    }

    // Extract time component (12h AM/PM or 24h HH:mm)
    int? hour;
    int minute = 0;
    final RegExp time12Regex = RegExp(r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b');
    final Match? t12 = time12Regex.firstMatch(clean);
    if (t12 != null) {
      hour = int.parse(t12.group(1)!);
      minute = int.tryParse(t12.group(2) ?? '0') ?? 0;
      final String ampm = t12.group(3)!;
      if (ampm == 'pm' && hour < 12) hour += 12;
      if (ampm == 'am' && hour == 12) hour = 0;
    } else {
      final RegExp time24Regex = RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)\b');
      final Match? t24 = time24Regex.firstMatch(clean);
      if (t24 != null) {
        hour = int.parse(t24.group(1)!);
        minute = int.parse(t24.group(2)!);
      }
    }

    // Strip the time component and "at" to isolate the date portion
    String datePart = clean
        .replaceAll(time12Regex, '')
        .replaceAll(RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)\b'), '')
        .replaceAll(RegExp(r'\bat\b'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    DateTime? baseDate = datePart.isNotEmpty
        ? resolveRelativeDate(datePart, referenceNow: now)
        : DateTime(now.year, now.month, now.day);

    if (baseDate == null && hour == null) return null;
    baseDate ??= DateTime(now.year, now.month, now.day);

    if (hour != null) {
      return DateTime(baseDate.year, baseDate.month, baseDate.day, hour, minute);
    }
    return baseDate;
  }

  /// Calculates whole calendar days between [referenceNow] and [target].
  static int daysUntil(DateTime target, {DateTime? referenceNow}) {
    final DateTime now = referenceNow ?? DateTime.now();
    final DateTime startDay = DateTime(now.year, now.month, now.day);
    final DateTime endDay = DateTime(target.year, target.month, target.day);
    return endDay.difference(startDay).inDays;
  }

  /// Adds calendar months safely, clamping to the target month's last day (e.g. Jan 31 -> Feb 28/29).
  static DateTime _addMonths(DateTime date, int months) {
    final int totalMonths = date.year * 12 + (date.month - 1) + months;
    final int targetYear = totalMonths ~/ 12;
    final int targetMonth = (totalMonths % 12) + 1;
    final int lastDayOfTargetMonth = DateTime(targetYear, targetMonth + 1, 0).day;
    final int targetDay = date.day > lastDayOfTargetMonth ? lastDayOfTargetMonth : date.day;
    return DateTime(targetYear, targetMonth, targetDay);
  }

  /// Adds days using Calendar arithmetic (handles leap years, February 29, month transitions)
  static DateTime _addDays(DateTime date, int days) {
    final DateTime target = date.add(Duration(days: days));
    return DateTime(target.year, target.month, target.day);
  }

  /// Validates whether a referenced date string in an email is logically consistent
  /// with the current calendar (e.g. not claiming today is an incorrect date).
  static bool validateDateConsistency(String text, DateTime referenceTime) {
    final String lower = text.toLowerCase();
    // Check for obvious date mismatches like "today is Monday" when today is Thursday
    final String actualDay = _formatDayOfWeek(referenceTime).toLowerCase();
    const List<String> allDays = <String>[
      'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'
    ];

    for (final String day in allDays) {
      if (day != actualDay && (lower.contains('today is $day') || lower.contains('this $day, today'))) {
        return false;
      }
    }
    return true;
  }
}
