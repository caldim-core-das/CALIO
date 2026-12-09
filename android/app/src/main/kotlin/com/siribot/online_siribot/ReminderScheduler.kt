package com.siribot.online_siribot

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import org.json.JSONArray

object ReminderScheduler {
    private const val TAG = "ReminderScheduler"
    const val ACTION_TRIGGER_REMINDER = "com.siribot.online_siribot.ACTION_TRIGGER_REMINDER"
    const val EXTRA_REMINDER_ID = "reminder_id"
    const val EXTRA_REMINDER_TITLE = "reminder_title"
    const val EXTRA_DUE_TIME = "due_time"
    const val EXTRA_IS_OVERDUE = "is_overdue"

    private const val PREFS_NAME = "siribot_prefs"
    private const val PREFS_KEY_REMINDERS = "siribot_productivity_reminders"
    private const val MAX_OVERDUE_WINDOW_MS = 24 * 60 * 60 * 1000L // 24 hours

    /**
     * Schedules an exact AlarmManager alarm for the specified reminder.
     * Uses setExactAndAllowWhileIdle where permitted, with fallback to setAndAllowWhileIdle.
     */
    fun scheduleReminder(
        context: Context,
        reminderId: String,
        title: String,
        dueTimeEpochMs: Long
    ): Boolean {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
        if (alarmManager == null) {
            Log.e(TAG, "[scheduleReminder] AlarmManager not available on device.")
            return false
        }

        val now = System.currentTimeMillis()
        if (dueTimeEpochMs <= now) {
            Log.w(TAG, "[scheduleReminder] Due time ($dueTimeEpochMs) is in the past (now=$now). Skipping future scheduling.")
            return false
        }

        val intent = Intent(context, ReminderNotificationReceiver::class.java).apply {
            action = ACTION_TRIGGER_REMINDER
            putExtra(EXTRA_REMINDER_ID, reminderId)
            putExtra(EXTRA_REMINDER_TITLE, title)
            putExtra(EXTRA_DUE_TIME, dueTimeEpochMs)
            putExtra(EXTRA_IS_OVERDUE, false)
        }

        val requestCode = getRequestCode(context, reminderId)
        val pendingIntent = PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Build Intent to open MainActivity when user taps the alarm clock UI
        val showIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("opened_from_reminder", true)
            putExtra(EXTRA_REMINDER_ID, reminderId)
        }
        val showPendingIntent = PendingIntent.getActivity(
            context,
            requestCode,
            showIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        try {
            var scheduledViaAlarmClock = false
            // Primary strategy: setAlarmClock.
            // On Android 6.0 through 15 (and specifically Vivo OriginOS / FuntouchOS),
            // setAlarmClock bypasses Doze mode, app standby throttling, and background execution limits.
            try {
                val alarmClockInfo = AlarmManager.AlarmClockInfo(dueTimeEpochMs, showPendingIntent)
                alarmManager.setAlarmClock(alarmClockInfo, pendingIntent)
                Log.i(TAG, "[scheduleReminder] Successfully scheduled via setAlarmClock for '$title' (id=$reminderId) at $dueTimeEpochMs.")
                scheduledViaAlarmClock = true
            } catch (secEx: SecurityException) {
                Log.w(TAG, "[scheduleReminder] setAlarmClock SecurityException: ${secEx.message}. Falling back to exact/idle alarm.")
            } catch (e: Exception) {
                Log.w(TAG, "[scheduleReminder] setAlarmClock error: ${e.message}. Falling back to exact/idle alarm.")
            }

            if (!scheduledViaAlarmClock) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    if (alarmManager.canScheduleExactAlarms()) {
                        alarmManager.setExactAndAllowWhileIdle(
                            AlarmManager.RTC_WAKEUP,
                            dueTimeEpochMs,
                            pendingIntent
                        )
                        Log.i(TAG, "[scheduleReminder] Scheduled exact alarm for '$title' (id=$reminderId) at $dueTimeEpochMs (canScheduleExactAlarms=true).")
                    } else {
                        alarmManager.setAndAllowWhileIdle(
                            AlarmManager.RTC_WAKEUP,
                            dueTimeEpochMs,
                            pendingIntent
                        )
                        Log.w(TAG, "[scheduleReminder] Exact alarms not permitted; scheduled inexact while-idle alarm for '$title'.")
                    }
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    alarmManager.setExactAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        dueTimeEpochMs,
                        pendingIntent
                    )
                    Log.i(TAG, "[scheduleReminder] Scheduled setExactAndAllowWhileIdle for '$title' at $dueTimeEpochMs.")
                } else {
                    alarmManager.setExact(
                        AlarmManager.RTC_WAKEUP,
                        dueTimeEpochMs,
                        pendingIntent
                    )
                    Log.i(TAG, "[scheduleReminder] Scheduled setExact for '$title' at $dueTimeEpochMs.")
                }
            }
            return true
        } catch (e: Exception) {
            Log.e(TAG, "[scheduleReminder] Exception scheduling alarm for '$title': ${e.message}", e)
            return false
        }
    }

    /**
     * Cancels any pending AlarmManager alarm for the given reminder,
     * supporting both the persisted collision-resistant request code and legacy hashCode-based alarms.
     */
    fun cancelReminder(context: Context, reminderId: String): Boolean {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return false
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val persistedCode = prefs.getInt("$PREFS_KEY_REQ_CODE_PREFIX$reminderId", -1)
        val legacyCode = reminderId.hashCode() and 0x7FFFFFFF

        var cancelledAny = false
        if (persistedCode > 0 && cancelPendingIntentForCode(context, alarmManager, persistedCode)) {
            cancelledAny = true
            Log.i(TAG, "[cancelReminder] Cancelled persisted alarm for reminder $reminderId (requestCode=$persistedCode).")
        }
        if (legacyCode != persistedCode && cancelPendingIntentForCode(context, alarmManager, legacyCode)) {
            cancelledAny = true
            Log.i(TAG, "[cancelReminder] Cancelled legacy hashCode alarm for reminder $reminderId (requestCode=$legacyCode).")
        }
        if (!cancelledAny) {
            Log.d(TAG, "[cancelReminder] No active pending alarm found for reminder $reminderId.")
        }
        return true
    }

    private fun cancelPendingIntentForCode(
        context: Context,
        alarmManager: AlarmManager,
        requestCode: Int
    ): Boolean {
        val intent = Intent(context, ReminderNotificationReceiver::class.java).apply {
            action = ACTION_TRIGGER_REMINDER
        }
        val pendingIntent = PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        ) ?: return false

        alarmManager.cancel(pendingIntent)
        pendingIntent.cancel()
        return true
    }

    /**
     * Reschedules all pending active reminders after device reboot, package update,
     * or system time / timezone changes.
     */
    fun rescheduleAllActiveReminders(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val rawJson = prefs.getString(PREFS_KEY_REMINDERS, null)
        if (rawJson.isNullOrEmpty()) {
            Log.i(TAG, "[rescheduleAllActiveReminders] No persisted reminders found in SharedPreferences.")
            return
        }

        try {
            val jsonArray = JSONArray(rawJson)
            val now = System.currentTimeMillis()
            var rescheduledCount = 0
            var overdueCount = 0

            for (i in 0 until jsonArray.length()) {
                val item = jsonArray.getJSONObject(i)
                val id = item.optString("id")
                val title = item.optString("title", "Reminder")
                val isCompleted = item.optBoolean("isCompleted", false)
                val dueTime = item.optLong("dueTimeEpochMs", 0L)

                if (isCompleted || dueTime <= 0L) {
                    continue
                }

                if (dueTime > now) {
                    // Future reminder: reschedule alarm
                    val ok = scheduleReminder(context, id, title, dueTime)
                    if (ok) rescheduledCount++
                } else {
                    // Overdue reminder: check if within overdue notification window
                    val elapsedSinceDue = now - dueTime
                    if (elapsedSinceDue <= MAX_OVERDUE_WINDOW_MS) {
                        Log.i(TAG, "[rescheduleAllActiveReminders] Reminder '$title' expired while device was off/rebooted ($elapsedSinceDue ms ago). Firing missed notification.")
                        triggerImmediateNotification(context, id, title, dueTime, isOverdue = true)
                        overdueCount++
                    } else {
                        Log.d(TAG, "[rescheduleAllActiveReminders] Reminder '$title' expired more than 24h ago; skipping notification.")
                    }
                }
            }

            Log.i(TAG, "[rescheduleAllActiveReminders] Complete. Rescheduled: $rescheduledCount, Overdue notified: $overdueCount.")
        } catch (e: Exception) {
            Log.e(TAG, "[rescheduleAllActiveReminders] Failed to parse and restore reminders: ${e.message}", e)
        }
    }

    private fun triggerImmediateNotification(
        context: Context,
        id: String,
        title: String,
        dueTime: Long,
        isOverdue: Boolean
    ) {
        val intent = Intent(context, ReminderNotificationReceiver::class.java).apply {
            action = ACTION_TRIGGER_REMINDER
            putExtra(EXTRA_REMINDER_ID, id)
            putExtra(EXTRA_REMINDER_TITLE, title)
            putExtra(EXTRA_DUE_TIME, dueTime)
            putExtra(EXTRA_IS_OVERDUE, isOverdue)
        }
        context.sendBroadcast(intent)
    }

    /**
     * Marks a reminder as notified / completed in SharedPreferences so it will not
     * trigger duplicate missed notifications upon device reboot.
     */
    fun markReminderNotified(context: Context, reminderId: String) {
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val rawJson = prefs.getString(PREFS_KEY_REMINDERS, null) ?: return
            val jsonArray = JSONArray(rawJson)
            var modified = false
            for (i in 0 until jsonArray.length()) {
                val item = jsonArray.getJSONObject(i)
                if (item.optString("id") == reminderId) {
                    item.put("isCompleted", true)
                    item.put("isNotified", true)
                    modified = true
                    break
                }
            }
            if (modified) {
                prefs.edit().putString(PREFS_KEY_REMINDERS, jsonArray.toString()).apply()
                Log.i(TAG, "[markReminderNotified] Marked reminder $reminderId as notified/completed in persistent storage.")
            }
        } catch (e: Exception) {
            Log.e(TAG, "[markReminderNotified] Failed to update reminder status: ${e.message}", e)
        }
    }

    private const val PREFS_KEY_NEXT_REQ_CODE = "siribot_next_reminder_req_code"
    private const val PREFS_KEY_REQ_CODE_PREFIX = "siribot_req_code_"

    @Synchronized
    private fun getRequestCode(context: Context, reminderId: String): Int {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val key = "$PREFS_KEY_REQ_CODE_PREFIX$reminderId"
        val existing = prefs.getInt(key, -1)
        if (existing > 0) {
            return existing
        }
        val next = prefs.getInt(PREFS_KEY_NEXT_REQ_CODE, 10000)
        val assigned = if (next <= 0 || next >= Int.MAX_VALUE - 1) 10000 else next
        prefs.edit()
            .putInt(key, assigned)
            .putInt(PREFS_KEY_NEXT_REQ_CODE, assigned + 1)
            .apply()
        return assigned
    }
}
