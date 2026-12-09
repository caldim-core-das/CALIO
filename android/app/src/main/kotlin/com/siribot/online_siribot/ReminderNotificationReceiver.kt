package com.siribot.online_siribot

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

class ReminderNotificationReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "ReminderReceiver"
        const val CHANNEL_ID = "siribot_reminders"
        private const val CHANNEL_NAME = "SiriBot Reminders"
        private const val CHANNEL_DESCRIPTION = "Notifications for scheduled tasks and personal reminders"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        Log.i(TAG, "[onReceive] Received broadcast action: $action")

        if (action != ReminderScheduler.ACTION_TRIGGER_REMINDER) {
            return
        }

        val reminderId = intent.getStringExtra(ReminderScheduler.EXTRA_REMINDER_ID) ?: "reminder_${System.currentTimeMillis()}"
        val reminderTitle = intent.getStringExtra(ReminderScheduler.EXTRA_REMINDER_TITLE) ?: "Reminder"
        val isOverdue = intent.getBooleanExtra(ReminderScheduler.EXTRA_IS_OVERDUE, false)

        Log.i(TAG, "[onReceive] Displaying notification for reminder '$reminderTitle' (id=$reminderId, isOverdue=$isOverdue)")

        // 1. Check POST_NOTIFICATIONS permission on Android 13+
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val hasPerm = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) {
                Log.w(TAG, "[onReceive] POST_NOTIFICATIONS permission not granted. Cannot post reminder notification.")
                return
            }
        }

        // 2. Ensure notification channel exists
        createNotificationChannel(context)

        // 3. Build intent to open MainActivity on notification tap
        val contentIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("opened_from_reminder", true)
            putExtra("reminder_id", reminderId)
        }
        val contentPendingIntent = PendingIntent.getActivity(
            context,
            reminderId.hashCode(),
            contentIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // 4. Construct high-priority notification
        val titleText = if (isOverdue) "Missed Reminder" else "Reminder"
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(titleText)
            .setContentText(reminderTitle)
            .setStyle(NotificationCompat.BigTextStyle().bigText(reminderTitle))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setContentIntent(contentPendingIntent)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .build()

        // 5. Post notification
        try {
            val notificationId = reminderId.hashCode() and 0x7FFFFFFF
            NotificationManagerCompat.from(context).notify(notificationId, notification)
            Log.i(TAG, "[onReceive] Notification posted successfully (notificationId=$notificationId).")
            // Mark reminder as notified in SharedPreferences so reboot won't fire a duplicate alert
            ReminderScheduler.markReminderNotified(context, reminderId)
        } catch (e: Exception) {
            Log.e(TAG, "[onReceive] Failed to post notification: ${e.message}", e)
        }
    }

    private fun createNotificationChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            if (notificationManager != null) {
                val existingChannel = notificationManager.getNotificationChannel(CHANNEL_ID)
                if (existingChannel == null) {
                    val channel = NotificationChannel(
                        CHANNEL_ID,
                        CHANNEL_NAME,
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        description = CHANNEL_DESCRIPTION
                        enableLights(true)
                        enableVibration(true)
                    }
                    notificationManager.createNotificationChannel(channel)
                    Log.i(TAG, "[createNotificationChannel] Notification channel '$CHANNEL_ID' created.")
                }
            }
        }
    }
}
