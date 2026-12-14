package com.siribot.online_siribot

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat

/**
 * Android Foreground Service holding the microphone foregroundServiceType,
 * persistent ongoing notification, and CPU wake lock for continuous
 * offline Sherpa-ONNX wake-word monitoring.
 */
class SiriBotBackgroundService : Service() {

    companion object {
        private const val TAG = "SiriBotBgService"
        const val ACTION_START = "com.siribot.online_siribot.action.START"
        const val ACTION_STOP = "com.siribot.online_siribot.action.STOP"
        const val ACTION_TEST_SHOW_OVERLAY = "com.siribot.online_siribot.action.TEST_SHOW_OVERLAY"
        const val ACTION_TEST_UPDATE_OVERLAY = "com.siribot.online_siribot.action.TEST_UPDATE_OVERLAY"
        const val ACTION_TEST_HIDE_OVERLAY = "com.siribot.online_siribot.action.TEST_HIDE_OVERLAY"
        const val NOTIFICATION_CHANNEL_ID = "calio_background_listening"
        private const val LEGACY_NOTIFICATION_CHANNEL_ID = "siribot_background_listening"
        const val NOTIFICATION_ID = 2001

        @Volatile
        var isRunning: Boolean = false
            private set
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private val wakeLockHandler = Handler(Looper.getMainLooper())
    private val wakeLockRenewRunnable = object : Runnable {
        override fun run() {
            if (isRunning) {
                acquireWakeLock()
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        Log.i(TAG, "[SiriBotBackgroundService] onCreate() invoked")
        FloatingOverlayManager.init(applicationContext)
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_START
        Log.i(TAG, "[SiriBotBackgroundService] onStartCommand(action=$action, flags=$flags, startId=$startId)")

        if (action == ACTION_STOP) {
            Log.i(TAG, "[SiriBotBackgroundService] ACTION_STOP received. Stopping foreground service...")
            stopForegroundService()
            stopSelf()
            return START_NOT_STICKY
        }

        if (action == ACTION_TEST_SHOW_OVERLAY) {
            val text = intent?.getStringExtra("transcript") ?: "Listening for your command..."
            val isFinal = intent?.getBooleanExtra("isFinal", false) ?: false
            val energy = intent?.getDoubleExtra("energy", 0.5) ?: 0.5
            val status = intent?.getStringExtra("status") ?: "listening"
            FloatingOverlayManager.showOverlay()
            FloatingOverlayManager.updateOverlay(text, isFinal, energy, status)
            return START_STICKY
        }

        if (action == ACTION_TEST_UPDATE_OVERLAY) {
            val text = intent?.getStringExtra("transcript")
            val isFinal = intent?.getBooleanExtra("isFinal", false) ?: false
            val energy = intent?.getDoubleExtra("energy", 0.0) ?: 0.0
            val status = intent?.getStringExtra("status")
            FloatingOverlayManager.updateOverlay(text, isFinal, energy, status)
            return START_STICKY
        }

        if (action == ACTION_TEST_HIDE_OVERLAY) {
            FloatingOverlayManager.hideOverlay()
            return START_STICKY
        }

        // Start as foreground service with ongoing notification
        acquireWakeLock()
        val notification = buildForegroundNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        isRunning = true
        Log.i(TAG, "[SiriBotBackgroundService] startForeground() active with FOREGROUND_SERVICE_TYPE_MICROPHONE")

        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        Log.i(TAG, "[SiriBotBackgroundService] onTaskRemoved() called (app swiped away from Recent Apps). Maintaining background listening.")
        // Ensure the notification and foreground service stay active
        val notification = buildForegroundNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            try {
                notificationManager.deleteNotificationChannel(LEGACY_NOTIFICATION_CHANNEL_ID)
            } catch (_: Exception) {}
            val name = "CALIO Voice Assistant"
            val descriptionText = "Keeps CALIO ready for hands-free voice activation"
            val importance = NotificationManager.IMPORTANCE_MIN
            val channel = NotificationChannel(NOTIFICATION_CHANNEL_ID, name, importance).apply {
                description = descriptionText
                setShowBadge(false)
                setSound(null, null)
                enableVibration(false)
            }
            notificationManager.createNotificationChannel(channel)
            Log.i(TAG, "[SiriBotBackgroundService] Notification channel created: $NOTIFICATION_CHANNEL_ID")
        }
    }

    private fun buildForegroundNotification(): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val prefs = getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE)
        val rawPhraseJson = prefs.getString("active_wake_phrase_config", null)
        val activePhrase = try {
            if (!rawPhraseJson.isNullOrBlank()) {
                org.json.JSONObject(rawPhraseJson).optString("phrase", "Jarvis").ifBlank { "Jarvis" }
            } else {
                "Jarvis"
            }
        } catch (_: Exception) {
            "Jarvis"
        }

        return NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
            .setContentTitle("CALIO Voice Assistant")
            .setContentText("Say \"$activePhrase\" anytime")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setSilent(true)
            .setShowWhen(false)
            .setContentIntent(pendingIntent)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    private fun acquireWakeLock() {
        try {
            wakeLockHandler.removeCallbacks(wakeLockRenewRunnable)
            if (wakeLock == null) {
                val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "SiriBot:BackgroundListeningWakeLock"
                ).apply {
                    setReferenceCounted(false)
                }
            }
            wakeLock?.acquire(60 * 60 * 1000L) // Renewed every 45 min while service runs
            wakeLockHandler.postDelayed(wakeLockRenewRunnable, 45 * 60 * 1000L)
            Log.i(TAG, "[SiriBotBackgroundService] Partial WakeLock acquired/renewed")
        } catch (e: Exception) {
            Log.w(TAG, "[SiriBotBackgroundService] Failed to acquire WakeLock: ${e.message}")
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLockHandler.removeCallbacks(wakeLockRenewRunnable)
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
                Log.i(TAG, "[SiriBotBackgroundService] Partial WakeLock released")
            }
            wakeLock = null
        } catch (e: Exception) {
            Log.w(TAG, "[SiriBotBackgroundService] Error releasing WakeLock: ${e.message}")
        }
    }

    private fun stopForegroundService() {
        isRunning = false
        try {
            NativeAudioRecordManager.stopRecording()
        } catch (_: Exception) {}
        try {
            FloatingOverlayManager.hideOverlay()
        } catch (_: Exception) {}
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (e: Exception) {
            Log.w(TAG, "[SiriBotBackgroundService] Error stopping foreground: ${e.message}")
        }
        releaseWakeLock()
    }

    override fun onDestroy() {
        Log.i(TAG, "[SiriBotBackgroundService] onDestroy() invoked")
        stopForegroundService()
        super.onDestroy()
    }
}
