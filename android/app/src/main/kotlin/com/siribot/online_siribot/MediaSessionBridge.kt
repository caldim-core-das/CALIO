package com.siribot.online_siribot

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Build
import android.util.Log
import android.view.KeyEvent

/**
 * Manages active Android MediaSession controls with user Notification Access
 * and provides best-effort global media key broadcast fallback.
 */
class MediaSessionBridge(private val context: Context) {
    companion object {
        private const val TAG = "MediaSessionBridge"
    }

    private val mediaSessionManager: MediaSessionManager? by lazy {
        context.getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager
    }

    private val audioManager: AudioManager? by lazy {
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    }

    /**
     * Checks if Notification Access (BIND_NOTIFICATION_LISTENER_SERVICE) is enabled.
     */
    fun isNotificationAccessGranted(): Boolean {
        val flat = android.provider.Settings.Secure.getString(
            context.contentResolver,
            "enabled_notification_listeners"
        ) ?: return false
        val pkgName = context.packageName
        return flat.contains(pkgName)
    }

    /**
     * Dispatches transport controls (play, pause, next, previous) to active media sessions.
     */
    fun controlActiveMedia(action: String): Map<String, Any> {
        val cleanAction = action.trim().lowercase()

        // 1. Try active MediaSession via NotificationListenerService component
        if (isNotificationAccessGranted() && mediaSessionManager != null) {
            try {
                val listenerComponent = ComponentName(context, NotificationListenerBridge::class.java)
                val controllers: List<MediaController> =
                    mediaSessionManager?.getActiveSessions(listenerComponent) ?: emptyList()

                if (controllers.isNotEmpty()) {
                    val activeController = controllers.firstOrNull { c ->
                        val state = c.playbackState?.state
                        state == PlaybackState.STATE_PLAYING || state == PlaybackState.STATE_BUFFERING
                    } ?: controllers.first()

                    val transport = activeController.transportControls
                    val targetPackage = activeController.packageName ?: "active player"

                    when (cleanAction) {
                        "pause" -> {
                            transport.pause()
                            return mapOf("success" to true, "verified" to true, "action" to "pause", "player" to targetPackage, "message" to "Paused playback in $targetPackage.")
                        }
                        "play", "resume" -> {
                            transport.play()
                            return mapOf("success" to true, "verified" to true, "action" to "play", "player" to targetPackage, "message" to "Resumed playback in $targetPackage.")
                        }
                        "next", "skip" -> {
                            transport.skipToNext()
                            return mapOf("success" to true, "verified" to true, "action" to "next", "player" to targetPackage, "message" to "Skipped to next track.")
                        }
                        "previous", "prev" -> {
                            transport.skipToPrevious()
                            return mapOf("success" to true, "verified" to true, "action" to "previous", "player" to targetPackage, "message" to "Playing previous track.")
                        }
                        "stop" -> {
                            transport.stop()
                            return mapOf("success" to true, "verified" to true, "action" to "stop", "player" to targetPackage, "message" to "Stopped playback.")
                        }
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "[controlActiveMedia] Error controlling MediaSession: ${e.message}")
            }
        }

        // 2. Best-Effort Fallback: Global ACTION_MEDIA_BUTTON key events via AudioManager
        val keyCode = when (cleanAction) {
            "pause" -> KeyEvent.KEYCODE_MEDIA_PAUSE
            "play", "resume" -> KeyEvent.KEYCODE_MEDIA_PLAY
            "next", "skip" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous", "prev" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            "stop" -> KeyEvent.KEYCODE_MEDIA_STOP
            else -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
        }

        try {
            audioManager?.let { am ->
                am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
                am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
                return mapOf(
                    "success" to true,
                    "verified" to false,
                    "action" to cleanAction,
                    "fallback" to "broadcast_key_event",
                    "message" to "Sent $cleanAction command to media system."
                )
            }
        } catch (e: Exception) {
            Log.e(TAG, "[controlActiveMedia] Fallback media key broadcast failed: ${e.message}")
        }

        return mapOf(
            "success" to false,
            "verified" to false,
            "action" to cleanAction,
            "message" to "No active media session detected and media broadcast failed."
        )
    }
}
