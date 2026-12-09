import datetime
from zoneinfo import ZoneInfo

from app.services.time_service import TimeService


def test_authoritative_context_asia_kolkata():
    svc = TimeService()
    ctx = svc.get_authoritative_context(
        current_device_time="Current Device Time: 5:45 PM IST (Thursday, November 26, 2026, UTC+05:30)"
    )
    assert ctx["date"] == "2026-11-26"
    assert ctx["weekday"] == "Thursday"
    assert ctx["timezone"] == "Asia/Kolkata"
    assert ctx["utc_offset"] == "+05:30"
    assert ctx["formatted_time_12h"] == "5:45 PM"
    assert "November 26, 2026" in ctx["system_prompt_block"]


def test_relative_dates_from_thursday_nov_26_2026():
    svc = TimeService()
    ref = "2026-11-26T17:45:00+05:30"

    assert svc.resolve_datetime("today", current_device_time=ref)["date"] == "2026-11-26"
    assert svc.resolve_datetime("yesterday", current_device_time=ref)["date"] == "2026-11-25"
    assert svc.resolve_datetime("tomorrow", current_device_time=ref)["date"] == "2026-11-27"
    assert svc.resolve_datetime("day after tomorrow", current_device_time=ref)["date"] == "2026-11-28"
    assert svc.resolve_datetime("next Monday", current_device_time=ref)["date"] == "2026-11-30"
    assert svc.resolve_datetime("this Monday", current_device_time=ref)["date"] == "2026-11-30"
    assert svc.resolve_datetime("last Friday", current_device_time=ref)["date"] == "2026-11-20"
    assert svc.resolve_datetime("coming Friday", current_device_time=ref)["date"] == "2026-11-27"
    assert svc.resolve_datetime("next week", current_device_time=ref)["date"] == "2026-12-03"
    assert svc.resolve_datetime("next month", current_device_time=ref)["date"] == "2026-12-26"
    assert svc.resolve_datetime("3 days ago", current_device_time=ref)["date"] == "2026-11-23"

    in_2h = svc.resolve_datetime("in 2 hours", current_device_time=ref)
    assert in_2h["date"] == "2026-11-26"
    assert in_2h["formatted_time_24h"] == "19:45"

    at_5pm_tmw = svc.resolve_datetime("at 5 PM tomorrow", current_device_time=ref)
    assert at_5pm_tmw["date"] == "2026-11-27"
    assert at_5pm_tmw["formatted_time_24h"] == "17:00"


def test_days_until_date():
    svc = TimeService()
    ref = "2026-11-26T10:00:00+05:30"
    res = svc.resolve_datetime("how many days until December 25, 2026", operation="days_between", current_device_time=ref)
    assert res["status"] == "success"
    assert res["days_difference"] == 29


def test_month_year_leap_year_and_midnight_boundaries():
    svc = TimeService()

    # Year rollover: Dec 31 -> Jan 1
    dec_31 = "2026-12-31T23:50:00+05:30"
    assert svc.resolve_datetime("tomorrow", current_device_time=dec_31)["date"] == "2027-01-01"
    # Midnight transition: 23:50 + 2 hours = Jan 1 01:50
    midnight_cross = svc.resolve_datetime("in 2 hours", current_device_time=dec_31)
    assert midnight_cross["date"] == "2027-01-01"
    assert midnight_cross["formatted_time_24h"] == "01:50"

    # Leap year Feb clamping: Jan 31, 2028 + 1 month -> Feb 29, 2028
    jan_31_leap = "2028-01-31T12:00:00+05:30"
    feb_leap = svc.resolve_datetime("next month", current_device_time=jan_31_leap)
    assert feb_leap["date"] == "2028-02-29"
    assert feb_leap["is_leap_year"] is True

    # Non-leap year Feb clamping: Jan 31, 2026 + 1 month -> Feb 28, 2026
    jan_31_non_leap = "2026-01-31T12:00:00+05:30"
    feb_non_leap = svc.resolve_datetime("next month", current_device_time=jan_31_non_leap)
    assert feb_non_leap["date"] == "2026-02-28"
    assert feb_non_leap["is_leap_year"] is False


def test_timezone_and_dst_conversion():
    svc = TimeService()
    # Winter (EST = UTC-5, IST = UTC+5:30 -> diff 10h30m)
    winter_ist = "2026-11-26T17:30:00+05:30"
    conv_winter = svc.resolve_datetime(
        "5:30 PM IST to America/New_York",
        operation="convert_timezone",
        target_timezone="America/New_York",
        current_device_time=winter_ist,
    )
    assert conv_winter["status"] == "success"
    assert conv_winter["formatted_time_24h"] == "07:00"

    # Summer DST (EDT = UTC-4, IST = UTC+5:30 -> diff 9h30m)
    summer_ist = "2026-07-15T17:30:00+05:30"
    conv_summer = svc.resolve_datetime(
        "5:30 PM IST to America/New_York",
        operation="convert_timezone",
        target_timezone="America/New_York",
        current_device_time=summer_ist,
    )
    assert conv_summer["status"] == "success"
    assert conv_summer["formatted_time_24h"] == "08:00"


def test_external_news_timestamp_validation():
    svc = TimeService()
    ref = datetime.datetime(2026, 11, 26, 17, 45, tzinfo=ZoneInfo("Asia/Kolkata"))
    today_rss = svc.validate_and_format_external_timestamp("Thu, 26 Nov 2026 11:00:00 GMT", reference_now=ref)
    assert today_rss["valid"] is True
    assert today_rss["is_today"] is True
    assert today_rss["recency"] == "Today"
    assert "4:30 PM IST" in today_rss["formatted_local"]

    old_rss = svc.validate_and_format_external_timestamp("Mon, 01 Apr 2024 08:00:00 GMT", reference_now=ref)
    assert old_rss["valid"] is True
    assert old_rss["is_historical"] is True
    assert "Historical (2024)" in old_rss["recency"]


def test_days_until_does_not_recurse_infinitely():
    svc = TimeService()
    res = svc.resolve_datetime(
        "days until",
        current_device_time="2026-12-04T10:00:00+05:30",
    )
    assert isinstance(res, dict)
    assert res["status"] in ("success", "error", "unresolved")
