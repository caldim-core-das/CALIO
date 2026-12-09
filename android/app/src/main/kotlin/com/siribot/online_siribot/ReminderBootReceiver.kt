package com.siribot.online_siribot

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class ReminderBootReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "ReminderBootReceiver"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        Log.i(TAG, "[onReceive] System event received: $action. Initiating active reminder restoration...")

        when (action) {
            Intent.ACTION_BOOT_COMPLETED,
            "android.intent.action.QUICKBOOT_POWERON",
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED -> {
                ReminderScheduler.rescheduleAllActiveReminders(context)
            }
            else -> {
                Log.w(TAG, "[onReceive] Rejected unsupported/unpermitted broadcast action: $action")
            }
        }
    }
}
