import calendar
import datetime
import email.utils
import re
from typing import Any, Dict, Optional, Tuple
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

# Common abbreviation / offset to IANA ZoneInfo mapping
TZ_ALIAS_MAP: Dict[str, str] = {
    "ist": "Asia/Kolkata",
    "asia/kolkata": "Asia/Kolkata",
    "asia/calcutta": "Asia/Kolkata",
    "utc": "UTC",
    "gmt": "UTC",
    "pst": "America/Los_Angeles",
    "pdt": "America/Los_Angeles",
    "est": "America/New_York",
    "edt": "America/New_York",
    "cst": "America/Chicago",
    "cdt": "America/Chicago",
    "mst": "America/Denver",
    "mdt": "America/Denver",
    "bst": "Europe/London",
    "cet": "Europe/Berlin",
    "cest": "Europe/Berlin",
    "jst": "Asia/Tokyo",
    "aest": "Australia/Sydney",
    "aedt": "Australia/Sydney",
    "sgt": "Asia/Singapore",
    "gst": "Asia/Dubai",
    "london": "Europe/London",
    "uk": "Europe/London",
    "new york": "America/New_York",
    "nyc": "America/New_York",
    "los angeles": "America/Los_Angeles",
    "tokyo": "Asia/Tokyo",
    "singapore": "Asia/Singapore",
    "dubai": "Asia/Dubai",
    "india": "Asia/Kolkata",
    "hosur": "Asia/Kolkata",
    "bengaluru": "Asia/Kolkata",
    "bangalore": "Asia/Kolkata",
    "sydney": "Australia/Sydney",
}

WEEKDAY_MAP: Dict[str, int] = {
    "monday": 0,
    "mon": 0,
    "tuesday": 1,
    "tue": 1,
    "tues": 1,
    "wednesday": 2,
    "wed": 2,
    "thursday": 3,
    "thu": 3,
    "thurs": 3,
    "friday": 4,
    "fri": 4,
    "saturday": 5,
    "sat": 5,
    "sunday": 6,
    "sun": 6,
}

MONTH_MAP: Dict[str, int] = {
    "january": 1, "jan": 1,
    "february": 2, "feb": 2,
    "march": 3, "mar": 3,
    "april": 4, "apr": 4,
    "may": 5,
    "june": 6, "jun": 6,
    "july": 7, "jul": 7,
    "august": 8, "aug": 8,
    "september": 9, "sep": 9, "sept": 9,
    "october": 10, "oct": 10,
    "november": 11, "nov": 11,
    "december": 12, "dec": 12,
}


class TimeService:
    """Single authoritative date, time, timezone, and calendar math provider for Jarvis."""

    DEFAULT_TZ = "Asia/Kolkata"

    def resolve_timezone(self, tz_hint: Optional[str] = None) -> ZoneInfo:
        """Resolve an IANA ZoneInfo from a hint, abbreviation, or city name."""
        if tz_hint and tz_hint.strip():
            clean = tz_hint.strip()
            lower = clean.lower()
            if lower in TZ_ALIAS_MAP:
                return ZoneInfo(TZ_ALIAS_MAP[lower])
            # Try direct IANA lookup
            try:
                return ZoneInfo(clean)
            except ZoneInfoNotFoundError:
                pass
            # Try matching UTC+05:30 etc.
            if "+05:30" in clean or "ist" in lower.split():
                return ZoneInfo("Asia/Kolkata")
        return ZoneInfo(self.DEFAULT_TZ)

    def _parse_device_time_string(self, raw: str, default_tz: ZoneInfo) -> Optional[datetime.datetime]:
        """Parse ISO-8601 or Flutter formatted device time string into an aware datetime."""
        s = raw.strip()
        if not s:
            return None

        # 1. Try ISO-8601 first
        try:
            iso_candidate = s.replace("Z", "+00:00")
            dt = datetime.datetime.fromisoformat(iso_candidate)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=default_tz)
            return dt
        except ValueError:
            pass

        # 2. Try Flutter's formatted context:
        # "Current Device Time: 5:45 PM IST (Thursday, November 26, 2026, UTC+05:30)"
        tz_match = re.search(r"UTC([+-]\d{2}):(\d{2})", s)
        parsed_tz: datetime.tzinfo = default_tz
        if tz_match:
            sign = 1 if tz_match.group(1).startswith("+") else -1
            hrs = int(tz_match.group(1)[1:])
            mins = int(tz_match.group(2))
            offset = datetime.timedelta(hours=sign * hrs, minutes=sign * mins)
            if offset == datetime.timedelta(hours=5, minutes=30):
                parsed_tz = ZoneInfo("Asia/Kolkata")
            else:
                parsed_tz = datetime.timezone(offset)

        time_match = re.search(r"(\d{1,2}):(\d{2})\s*(AM|PM)", s, re.IGNORECASE)
        date_match = re.search(
            r"(January|February|March|April|May|June|July|August|September|October|November|December)\s+(\d{1,2}),\s*(\d{4})",
            s,
            re.IGNORECASE,
        )
        if date_match:
            month = MONTH_MAP[date_match.group(1).lower()]
            day = int(date_match.group(2))
            year = int(date_match.group(3))
            hour, minute = 0, 0
            if time_match:
                hour = int(time_match.group(1))
                minute = int(time_match.group(2))
                ampm = time_match.group(3).upper()
                if ampm == "PM" and hour < 12:
                    hour += 12
                elif ampm == "AM" and hour == 12:
                    hour = 0
            return datetime.datetime(year, month, day, hour, minute, tzinfo=parsed_tz)

        return None

    def get_authoritative_now(
        self,
        current_device_time: Optional[str] = None,
        timezone_name: Optional[str] = None,
    ) -> Tuple[datetime.datetime, ZoneInfo]:
        """Return the authoritative timezone-aware current datetime and ZoneInfo."""
        tz = self.resolve_timezone(timezone_name)
        if current_device_time:
            # Check if current_device_time contains a timezone hint
            if not timezone_name:
                if re.search(r"\bIST\b", current_device_time) or "+05:30" in current_device_time:
                    tz = ZoneInfo("Asia/Kolkata")
            parsed = self._parse_device_time_string(current_device_time, tz)
            if parsed is not None:
                if isinstance(parsed.tzinfo, ZoneInfo):
                    tz = parsed.tzinfo
                    return parsed.astimezone(tz), tz
                if parsed.tzinfo is not None and not timezone_name:
                    return parsed, tz
                return parsed.astimezone(tz), tz

        return datetime.datetime.now(tz), tz

    def get_authoritative_context(
        self,
        current_device_time: Optional[str] = None,
        timezone_name: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Build a complete, authoritative date/time context dictionary and LLM prompt block."""
        now_dt, tz = self.get_authoritative_now(current_device_time, timezone_name)
        offset = now_dt.utcoffset() or datetime.timedelta(0)
        total_mins = int(offset.total_seconds() // 60)
        sign = "+" if total_mins >= 0 else "-"
        abs_mins = abs(total_mins)
        offset_str = f"{sign}{abs_mins // 60:02d}:{abs_mins % 60:02d}"
        tz_abbr = now_dt.tzname() or offset_str
        tz_key = getattr(tz, "key", str(tz))

        formatted_date = now_dt.strftime("%B %d, %Y").replace(" 0", " ")
        formatted_time_12h = now_dt.strftime("%I:%M %p").lstrip("0")
        formatted_time_24h = now_dt.strftime("%H:%M")
        weekday = now_dt.strftime("%A")

        prompt_block = (
            "[Authoritative Date & Time Context — GROUND TRUTH]\n"
            f"- Current Local Date: {weekday}, {formatted_date} ({now_dt.strftime('%Y-%m-%d')})\n"
            f"- Current Local Time: {formatted_time_12h} ({formatted_time_24h})\n"
            f"- Device Timezone: {tz_key} ({tz_abbr}, UTC{offset_str})\n"
            f"- ISO-8601 Timestamp: {now_dt.isoformat()}\n"
            "CRITICAL DATE/TIME RULES:\n"
            "1. ALWAYS use this exact date, year, weekday, and timezone as ground truth. NEVER assume a date or year from training data.\n"
            "2. For any relative date ('today', 'tomorrow', 'next Monday', 'last Friday', 'in 2 hours', '3 days ago'), "
            "day-count calculation ('how many days until...'), or timezone conversion, call the `resolve_datetime` tool so calendar math is 100% exact.\n"
            "3. When drafting emails, reminders, or calendar events with relative dates, resolve them to the exact calendar date.\n"
            "4. When reporting news, weather, or search results, state dates accurately and distinguish current from historical information."
        )

        return {
            "iso_timestamp": now_dt.isoformat(),
            "date": now_dt.strftime("%Y-%m-%d"),
            "year": now_dt.year,
            "month": now_dt.month,
            "day": now_dt.day,
            "weekday": weekday,
            "formatted_date": formatted_date,
            "formatted_time_12h": formatted_time_12h,
            "formatted_time_24h": formatted_time_24h,
            "timezone": tz_key,
            "timezone_abbr": tz_abbr,
            "utc_offset": offset_str,
            "system_prompt_block": prompt_block,
        }

    def _add_months(self, dt: datetime.datetime, months: int) -> datetime.datetime:
        """Add or subtract calendar months, clamping day to the target month's length."""
        month_index = dt.month - 1 + months
        target_year = dt.year + month_index // 12
        target_month = month_index % 12 + 1
        last_day = calendar.monthrange(target_year, target_month)[1]
        target_day = min(dt.day, last_day)
        return dt.replace(year=target_year, month=target_month, day=target_day)

    def _parse_time_component(self, text: str) -> Optional[Tuple[int, int]]:
        """Extract explicit clock time (e.g. '5 PM', '17:30', '9:15 am') from text."""
        match = re.search(r"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", text, re.IGNORECASE)
        if match:
            hour = int(match.group(1))
            minute = int(match.group(2) or 0)
            ampm = match.group(3).upper()
            if ampm == "PM" and hour < 12:
                hour += 12
            elif ampm == "AM" and hour == 12:
                hour = 0
            if 0 <= hour <= 23 and 0 <= minute <= 59:
                return hour, minute

        match_24 = re.search(r"\b([01]?\d|2[0-3]):([0-5]\d)\b", text)
        if match_24:
            return int(match_24.group(1)), int(match_24.group(2))

        return None

    def _parse_explicit_date(self, text: str, default_year: int) -> Optional[datetime.date]:
        """Parse an explicit calendar date like '2026-12-25', 'Dec 25', '25 December 2026'."""
        iso_match = re.search(r"\b(\d{4})-(\d{1,2})-(\d{1,2})\b", text)
        if iso_match:
            try:
                return datetime.date(int(iso_match.group(1)), int(iso_match.group(2)), int(iso_match.group(3)))
            except ValueError:
                return None

        # "December 25, 2026" or "Dec 25"
        m1 = re.search(
            r"\b(january|jan|february|feb|march|mar|april|apr|may|june|jun|july|jul|august|aug|september|sept|sep|october|oct|november|nov|december|dec)\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s*(\d{4}))?\b",
            text,
            re.IGNORECASE,
        )
        if m1:
            month = MONTH_MAP[m1.group(1).lower()]
            day = int(m1.group(2))
            year = int(m1.group(3)) if m1.group(3) else default_year
            try:
                return datetime.date(year, month, day)
            except ValueError:
                return None

        # "25 December 2026" or "25th Dec"
        m2 = re.search(
            r"\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(january|jan|february|feb|march|mar|april|apr|may|june|jun|july|jul|august|aug|september|sept|sep|october|oct|november|nov|december|dec)(?:,?\s*(\d{4}))?\b",
            text,
            re.IGNORECASE,
        )
        if m2:
            day = int(m2.group(1))
            month = MONTH_MAP[m2.group(2).lower()]
            year = int(m2.group(3)) if m2.group(3) else default_year
            try:
                return datetime.date(year, month, day)
            except ValueError:
                return None

        return None

    def resolve_datetime(
        self,
        expression: str,
        operation: str = "resolve",
        target_timezone: Optional[str] = None,
        current_device_time: Optional[str] = None,
        device_timezone: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Deterministically resolve relative dates, date differences, or timezone conversions."""
        now_dt, tz = self.get_authoritative_now(current_device_time, device_timezone)
        clean = expression.strip()
        lower = clean.lower()

        if not clean:
            return {
                "status": "error",
                "message": "Empty date/time expression provided.",
            }

        # 1. Timezone conversion or remote city time
        has_tz_target = any(
            re.search(rf"\b(?:to|in)\s+{re.escape(alias)}\b", lower)
            for alias in TZ_ALIAS_MAP
        )
        if operation == "convert_timezone" or target_timezone or " time in " in lower or has_tz_target:
            target_tz_name = target_timezone
            source_tz_name = None
            for alias in TZ_ALIAS_MAP:
                if not target_tz_name and re.search(rf"\b(?:to|in)\s+{re.escape(alias)}\b", lower):
                    target_tz_name = alias
                if not source_tz_name and re.search(rf"\b{re.escape(alias)}\b\s+(?:to|in)\b", lower):
                    source_tz_name = alias
            if target_tz_name:
                dest_tz = self.resolve_timezone(target_tz_name)
                src_tz = self.resolve_timezone(source_tz_name) if source_tz_name else now_dt.tzinfo
                time_comp = self._parse_time_component(lower)
                base_dt = now_dt.astimezone(src_tz) if src_tz else now_dt
                if time_comp:
                    base_dt = base_dt.replace(hour=time_comp[0], minute=time_comp[1], second=0, microsecond=0)
                converted = base_dt.astimezone(dest_tz)
                return {
                    "status": "success",
                    "operation": "convert_timezone",
                    "source_timestamp": base_dt.isoformat(),
                    "target_timezone": getattr(dest_tz, "key", str(dest_tz)),
                    "converted_iso": converted.isoformat(),
                    "formatted_date": converted.strftime("%A, %B %d, %Y").replace(" 0", " "),
                    "formatted_time_12h": converted.strftime("%I:%M %p").lstrip("0"),
                    "formatted_time_24h": converted.strftime("%H:%M"),
                }

        # 2. Days until / date difference
        if operation == "days_between" or "how many days" in lower or "days until" in lower or "days left" in lower or "days remain" in lower or "days to" in lower:
            target_date = self._parse_explicit_date(lower, now_dt.year)
            if target_date is None:
                sub_expr = re.sub(r"^(?:how\s+many\s+)?days\s+(?:until|left|remain(?:ing)?|to)\s*", "", lower).strip()
                if sub_expr and sub_expr != lower:
                    rel_res = self.resolve_datetime(
                        sub_expr,
                        operation="resolve",
                        current_device_time=now_dt.isoformat(),
                        device_timezone=getattr(tz, "key", str(tz)),
                    )
                    if rel_res.get("status") == "success" and rel_res.get("date"):
                        target_date = datetime.date.fromisoformat(rel_res["date"])
            if target_date is None and operation == "days_between":
                return {
                    "status": "error",
                    "message": f"Could not resolve a valid target date from '{clean}'.",
                }

            if target_date is not None:
                # If no explicit year was in the query and target_date already passed this year, check next year if "until"
                has_explicit_year = bool(re.search(r"\b\d{4}\b", lower))
                if not has_explicit_year and target_date < now_dt.date() and ("until" in lower or "remain" in lower or "left" in lower):
                    try:
                        target_date = target_date.replace(year=now_dt.year + 1)
                    except ValueError:
                        # Leap day Feb 29 -> find next leap year
                        y = now_dt.year + 1
                        while not calendar.isleap(y):
                            y += 1
                        target_date = datetime.date(y, 2, 29)

                delta_days = (target_date - now_dt.date()).days
                return {
                    "status": "success",
                    "operation": "days_between",
                    "from_date": now_dt.date().isoformat(),
                    "to_date": target_date.isoformat(),
                    "to_weekday": target_date.strftime("%A"),
                    "to_formatted": target_date.strftime("%B %d, %Y").replace(" 0", " "),
                    "days_difference": delta_days,
                }

        # 3. Relative time offsets (hours, minutes)
        time_comp = self._parse_time_component(lower)
        target_dt: Optional[datetime.datetime] = None

        in_hours = re.search(r"\bin\s+(\d+)\s+hours?\b", lower)
        in_mins = re.search(r"\bin\s+(\d+)\s+minutes?\b", lower)
        hours_ago = re.search(r"\b(\d+)\s+hours?\s+ago\b", lower)
        mins_ago = re.search(r"\b(\d+)\s+minutes?\s+ago\b", lower)

        if in_hours:
            target_dt = now_dt + datetime.timedelta(hours=int(in_hours.group(1)))
        elif in_mins:
            target_dt = now_dt + datetime.timedelta(minutes=int(in_mins.group(1)))
        elif hours_ago:
            target_dt = now_dt - datetime.timedelta(hours=int(hours_ago.group(1)))
        elif mins_ago:
            target_dt = now_dt - datetime.timedelta(minutes=int(mins_ago.group(1)))

        # 4. Relative day / week / month / year offsets
        if target_dt is None:
            in_days = re.search(r"\bin\s+(\d+)\s+days?\b", lower)
            days_ago = re.search(r"\b(\d+)\s+days?\s+ago\b", lower)
            in_weeks = re.search(r"\bin\s+(\d+)\s+weeks?\b", lower)
            weeks_ago = re.search(r"\b(\d+)\s+weeks?\s+ago\b", lower)
            in_months = re.search(r"\bin\s+(\d+)\s+months?\b", lower)
            months_ago = re.search(r"\b(\d+)\s+months?\s+ago\b", lower)

            if "day after tomorrow" in lower:
                target_dt = now_dt + datetime.timedelta(days=2)
            elif "day before yesterday" in lower:
                target_dt = now_dt - datetime.timedelta(days=2)
            elif "tomorrow" in lower:
                target_dt = now_dt + datetime.timedelta(days=1)
            elif "yesterday" in lower:
                target_dt = now_dt - datetime.timedelta(days=1)
            elif "today" in lower or "now" == lower:
                target_dt = now_dt
            elif in_days:
                target_dt = now_dt + datetime.timedelta(days=int(in_days.group(1)))
            elif days_ago:
                target_dt = now_dt - datetime.timedelta(days=int(days_ago.group(1)))
            elif in_weeks:
                target_dt = now_dt + datetime.timedelta(weeks=int(in_weeks.group(1)))
            elif weeks_ago:
                target_dt = now_dt - datetime.timedelta(weeks=int(weeks_ago.group(1)))
            elif "next week" in lower:
                target_dt = now_dt + datetime.timedelta(days=7)
            elif "last week" in lower:
                target_dt = now_dt - datetime.timedelta(days=7)
            elif in_months:
                target_dt = self._add_months(now_dt, int(in_months.group(1)))
            elif months_ago:
                target_dt = self._add_months(now_dt, -int(months_ago.group(1)))
            elif "next month" in lower:
                target_dt = self._add_months(now_dt, 1)
            elif "last month" in lower:
                target_dt = self._add_months(now_dt, -1)
            elif "end of this month" in lower or "end of month" in lower:
                last_day = calendar.monthrange(now_dt.year, now_dt.month)[1]
                target_dt = now_dt.replace(day=last_day)
            elif "end of this year" in lower or "end of year" in lower:
                target_dt = now_dt.replace(month=12, day=31)
            else:
                # Weekday resolution: "this Monday", "next Monday", "last Friday", "coming Friday"
                for day_name, target_wd in WEEKDAY_MAP.items():
                    if re.search(rf"\b{day_name}\b", lower):
                        current_wd = now_dt.weekday()
                        if re.search(rf"\blast\s+{day_name}\b", lower):
                            diff = target_wd - current_wd
                            if diff >= 0:
                                diff -= 7
                        elif re.search(rf"\bnext\s+{day_name}\b", lower):
                            diff = target_wd - current_wd
                            if diff <= 0:
                                diff += 7
                        elif re.search(rf"\bcoming\s+{day_name}\b", lower):
                            diff = target_wd - current_wd
                            if diff <= 0:
                                diff += 7
                        else:
                            # "this <day>" or bare "<day>"
                            diff = target_wd - current_wd
                            if diff < 0:
                                diff += 7
                        target_dt = now_dt + datetime.timedelta(days=diff)
                        break

        # 5. Explicit date fallback
        if target_dt is None:
            explicit = self._parse_explicit_date(lower, now_dt.year)
            if explicit is not None:
                target_dt = datetime.datetime(
                    explicit.year, explicit.month, explicit.day,
                    now_dt.hour, now_dt.minute, tzinfo=tz,
                )

        if target_dt is None:
            return {
                "status": "unresolved",
                "message": f"Could not deterministically parse '{clean}' as a calendar date or time.",
                "current_date": now_dt.date().isoformat(),
                "current_time_12h": now_dt.strftime("%I:%M %p").lstrip("0"),
            }

        # Apply explicit clock time if one was supplied alongside a date (e.g. "at 5 PM tomorrow")
        if time_comp is not None and not (in_hours or in_mins or hours_ago or mins_ago):
            target_dt = target_dt.replace(hour=time_comp[0], minute=time_comp[1], second=0, microsecond=0)

        return {
            "status": "success",
            "operation": "resolve",
            "expression": clean,
            "iso_timestamp": target_dt.isoformat(),
            "date": target_dt.strftime("%Y-%m-%d"),
            "weekday": target_dt.strftime("%A"),
            "formatted_date": target_dt.strftime("%B %d, %Y").replace(" 0", " "),
            "formatted_time_12h": target_dt.strftime("%I:%M %p").lstrip("0"),
            "formatted_time_24h": target_dt.strftime("%H:%M"),
            "timezone": getattr(tz, "key", str(tz)),
            "is_leap_year": calendar.isleap(target_dt.year),
            "days_from_today": (target_dt.date() - now_dt.date()).days,
        }

    def validate_and_format_external_timestamp(
        self,
        raw_timestamp: str,
        target_timezone: Optional[str] = None,
        reference_now: Optional[datetime.datetime] = None,
    ) -> Dict[str, Any]:
        """Parse an external API timestamp (RFC 2822 or ISO-8601), validate it, and convert to local time."""
        tz = self.resolve_timezone(target_timezone)
        ref = reference_now or datetime.datetime.now(tz)
        raw = (raw_timestamp or "").strip()
        if not raw:
            return {"valid": False, "label": "Unknown date", "raw": raw_timestamp}

        parsed_dt: Optional[datetime.datetime] = None

        # Try ISO-8601
        try:
            dt = datetime.datetime.fromisoformat(raw.replace("Z", "+00:00"))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=tz)
            parsed_dt = dt.astimezone(tz)
        except ValueError:
            pass

        # Try RFC 2822 (Google News RSS pubDate)
        if parsed_dt is None:
            try:
                dt = email.utils.parsedate_to_datetime(raw)
                if dt.tzinfo is None:
                    dt = dt.replace(tzinfo=datetime.timezone.utc)
                parsed_dt = dt.astimezone(tz)
            except Exception:
                pass

        if parsed_dt is None:
            return {"valid": False, "label": f"Unparsed date ({raw})", "raw": raw}

        delta_days = (parsed_dt.date() - ref.date()).days
        if delta_days == 0:
            recency = "Today"
        elif delta_days == -1:
            recency = "Yesterday"
        elif delta_days < -1:
            recency = f"{abs(delta_days)} days ago" if abs(delta_days) <= 30 else f"Historical ({parsed_dt.year})"
        elif delta_days == 1:
            recency = "Tomorrow"
        else:
            recency = f"Future ({parsed_dt.strftime('%b %d, %Y')})"

        formatted_local = parsed_dt.strftime("%b %d, %Y at %I:%M %p").replace(" 0", " ")
        tz_abbr = parsed_dt.tzname() or getattr(tz, "key", "Local")
        return {
            "valid": True,
            "iso_local": parsed_dt.isoformat(),
            "date": parsed_dt.strftime("%Y-%m-%d"),
            "formatted_local": f"{formatted_local} {tz_abbr}",
            "recency": recency,
            "is_today": delta_days == 0,
            "is_historical": delta_days < -30,
        }


time_service = TimeService()
