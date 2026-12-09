package com.siribot.online_siribot

import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Intent
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log

/**
 * Android NotificationListenerService implementation allowing Jarvis to inspect
 * incoming messaging notifications and perform user-permitted inline replies.
 */
class NotificationListenerBridge : NotificationListenerService() {
    companion object {
        private const val TAG = "NotificationBridge"
        private var instance: NotificationListenerBridge? = null

        fun getInstance(): NotificationListenerBridge? = instance

        /**
         * Dispatches a quick reply to an active notification from a given package.
         */
        fun replyToActiveNotification(packageName: String, replyText: String): Map<String, Any> {
            val bridge = instance ?: return mapOf(
                "success" to false,
                "message" to "NotificationListenerService is not connected or Notification Access not granted."
            )

            try {
                val activeNotifications = bridge.activeNotifications ?: emptyArray()
                for (sbn in activeNotifications) {
                    if (sbn.packageName.equals(packageName, ignoreCase = true) || packageName.isEmpty()) {
                        val notification = sbn.notification
                        val actions = notification.actions ?: continue

                        for (action in actions) {
                            val remoteInputs = action.remoteInputs ?: continue
                            for (remoteInput in remoteInputs) {
                                val bundle = Bundle().apply {
                                    putCharSequence(remoteInput.resultKey, replyText)
                                }
                                val intent = Intent()
                                RemoteInput.addResultsToIntent(arrayOf(remoteInput), intent, bundle)
                                action.actionIntent.send(bridge, 0, intent)
                                Log.i(TAG, "[replyToActiveNotification] Successfully sent inline reply to ${sbn.packageName}")
                                return mapOf(
                                    "success" to true,
                                    "targetPackage" to sbn.packageName,
                                    "message" to "Replied to message from ${sbn.packageName}."
                                )
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "[replyToActiveNotification] Error: ${e.message}")
                return mapOf("success" to false, "message" to "Failed to dispatch reply: ${e.message}")
            }

            return mapOf(
                "success" to false,
                "message" to "No replyable active notification found for package: $packageName"
            )
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        Log.i(TAG, "[NotificationListenerBridge] onListenerConnected")
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        if (instance == this) {
            instance = null
        }
        Log.i(TAG, "[NotificationListenerBridge] onListenerDisconnected")
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        // Notification posted: Available for active conversation context inspection
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        // Notification dismissed
    }
}
