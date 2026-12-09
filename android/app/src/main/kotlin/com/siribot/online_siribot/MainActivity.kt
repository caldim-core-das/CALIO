package com.siribot.online_siribot

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.AlarmClock
import android.provider.MediaStore
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import androidx.annotation.NonNull
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import android.content.IntentFilter
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.util.Collections
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    companion object {
        private const val TAG = "SiriBotAudio"
        private const val ENGINE_CACHE_ID = "siribot_flutter_engine"
        private const val METHOD_CHANNEL = "com.siribot.online_siribot/audio_record"
        private const val EVENT_CHANNEL = "com.siribot.online_siribot/audio_stream"
        private const val BG_METHOD_CHANNEL = "com.siribot.online_siribot/background_service"
        private const val TTS_CHANNEL = "com.siribot.online_siribot/tts"
        private const val LIVE_AUDIO_CHANNEL = "com.siribot.online_siribot/live_audio"
        private const val OVERLAY_CHANNEL = "com.siribot.online_siribot/overlay"
        private const val SECURE_VAULT_CHANNEL = "com.siribot.online_siribot/secure_vault"
        private const val VAULT_KEY_ALIAS = "siribot_oauth_vault_key"
        private const val VAULT_PREFS = "siribot_secure_vault"
        private const val PERMISSION_REQUEST_CODE = 1001
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 1002

        @Volatile
        private var activeActivityRef: java.lang.ref.WeakReference<MainActivity>? = null

        init {
            try {
                System.loadLibrary("onnxruntime")
                Log.i(TAG, "[Native] Pre-loaded libonnxruntime.so successfully via System.loadLibrary")
            } catch (e: Throwable) {
                Log.e(TAG, "[Native ERROR] Failed to load libonnxruntime.so: $e")
            }
            try {
                System.loadLibrary("sherpa-onnx-cxx-api")
                Log.i(TAG, "[Native] Pre-loaded libsherpa-onnx-cxx-api.so successfully via System.loadLibrary")
            } catch (e: Throwable) {
                Log.w(TAG, "[Native NOTICE] libsherpa-onnx-cxx-api.so: $e")
            }
            try {
                System.loadLibrary("sherpa-onnx-c-api")
                Log.i(TAG, "[Native] Pre-loaded libsherpa-onnx-c-api.so successfully via System.loadLibrary")
            } catch (e: Throwable) {
                Log.e(TAG, "[Native ERROR] Failed to load libsherpa-onnx-c-api.so: $e")
            }
        }
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingRequestedPermission: String? = null
    private var pendingNotificationResult: MethodChannel.Result? = null
    private var textToSpeech: TextToSpeech? = null
    private var isTtsReady: Boolean = false
    private val pendingSpeechQueue = mutableListOf<String>()
    private val activeUtteranceIds = Collections.synchronizedSet(mutableSetOf<String>())
    private var bgMethodChannel: MethodChannel? = null
    private var ttsMethodChannel: MethodChannel? = null
    private var isFlashlightOn: Boolean = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private var launchReminderId: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        activeActivityRef = java.lang.ref.WeakReference(this)
        initTextToSpeech()
        handleLaunchIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        activeActivityRef = java.lang.ref.WeakReference(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleLaunchIntent(intent)
    }

    private fun handleLaunchIntent(intent: Intent?) {
        if (intent?.getBooleanExtra("opened_from_reminder", false) == true) {
            launchReminderId = intent.getStringExtra("reminder_id")
            Log.i(TAG, "[handleLaunchIntent] Opened from reminder notification: $launchReminderId")
        }
    }

    private fun initTextToSpeech() {
        if (textToSpeech == null) {
            textToSpeech = TextToSpeech(applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    val langResult = textToSpeech?.setLanguage(Locale.US)
                    if (langResult == TextToSpeech.LANG_MISSING_DATA || langResult == TextToSpeech.LANG_NOT_SUPPORTED) {
                        Log.w(TAG, "[TTS] Locale.US missing or unsupported, falling back to default")
                        textToSpeech?.setLanguage(Locale.getDefault())
                    }
                    selectSweetFemaleVoice()
                    isTtsReady = true
                    Log.i(TAG, "[TTS] TextToSpeech initialized successfully")
                    setupUtteranceProgressListener()

                    synchronized(pendingSpeechQueue) {
                        for (text in pendingSpeechQueue) {
                            executeSpeakText(text)
                        }
                        pendingSpeechQueue.clear()
                    }
                } else {
                    Log.e(TAG, "[TTS ERROR] TextToSpeech initialization failed: status=$status")
                    mainHandler.post {
                        ttsMethodChannel?.invokeMethod("onTtsError", mapOf("errorCode" to status))
                    }
                }
            }
        } else {
            setupUtteranceProgressListener()
        }
    }

    private fun selectSweetFemaleVoice() {
        val tts = textToSpeech ?: return
        try {
            val voices = tts.voices
            if (!voices.isNullOrEmpty()) {
                val femaleHints = listOf("female", "sfg", "tpf", "tpc", "iog", "ene", "end", "sfb", "wavenet-f", "neural2-f")
                val maleHints = listOf("male", "iom", "tpd", "sfd", "enc", "en-us-x-iom", "en-in-x-enc")
                val preferred = voices.firstOrNull { v ->
                    val name = v.name.lowercase(Locale.ROOT)
                    val isEn = v.locale.language.equals("en", ignoreCase = true)
                    val looksFemale = femaleHints.any { name.contains(it) } &&
                        maleHints.none { name.contains(it) }
                    isEn && !v.isNetworkConnectionRequired && looksFemale
                } ?: voices.firstOrNull { v ->
                    val name = v.name.lowercase(Locale.ROOT)
                    v.locale.language.equals("en", ignoreCase = true) &&
                        femaleHints.any { name.contains(it) } &&
                        maleHints.none { name.contains(it) }
                }
                if (preferred != null) {
                    tts.voice = preferred
                    Log.i(TAG, "[TTS] Selected female voice: ${preferred.name}")
                }
            }
            tts.setPitch(1.12f)
            tts.setSpeechRate(0.98f)
        } catch (e: Exception) {
            Log.w(TAG, "[TTS] Unable to customize female voice: ${e.message}")
        }
    }

    private fun setupUtteranceProgressListener() {
        textToSpeech?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {
                Log.d(TAG, "[TTS] Utterance onStart: $utteranceId, activeRemaining=${activeUtteranceIds.size}")
                mainHandler.post {
                    ttsMethodChannel?.invokeMethod("onTtsStart", mapOf("utteranceId" to utteranceId))
                }
            }

            override fun onDone(utteranceId: String?) {
                if (utteranceId != null) {
                    activeUtteranceIds.remove(utteranceId)
                }
                val isCompletelyFinished = activeUtteranceIds.isEmpty()
                Log.d(TAG, "[TTS] Utterance onDone: $utteranceId, remaining=${activeUtteranceIds.size}, isDone=$isCompletelyFinished")
                if (isCompletelyFinished) {
                    mainHandler.post {
                        ttsMethodChannel?.invokeMethod("onTtsDone", mapOf("utteranceId" to utteranceId, "finished" to true))
                    }
                }
            }

            override fun onError(utteranceId: String?) {
                Log.e(TAG, "[TTS] Utterance onError: $utteranceId")
                if (utteranceId != null) {
                    activeUtteranceIds.remove(utteranceId)
                }
                if (activeUtteranceIds.isEmpty()) {
                    mainHandler.post {
                        ttsMethodChannel?.invokeMethod("onTtsError", mapOf("utteranceId" to utteranceId, "errorCode" to -1))
                    }
                }
            }

            override fun onError(utteranceId: String?, errorCode: Int) {
                Log.e(TAG, "[TTS] Utterance onError: $utteranceId, errorCode=$errorCode")
                if (utteranceId != null) {
                    activeUtteranceIds.remove(utteranceId)
                }
                if (activeUtteranceIds.isEmpty()) {
                    mainHandler.post {
                        ttsMethodChannel?.invokeMethod("onTtsError", mapOf("utteranceId" to utteranceId, "errorCode" to errorCode))
                    }
                }
            }

            override fun onStop(utteranceId: String?, interrupted: Boolean) {
                Log.d(TAG, "[TTS] Utterance onStop: $utteranceId, interrupted=$interrupted")
                if (utteranceId != null) {
                    activeUtteranceIds.remove(utteranceId)
                }
                if (activeUtteranceIds.isEmpty()) {
                    mainHandler.post {
                        ttsMethodChannel?.invokeMethod("onTtsDone", mapOf("utteranceId" to utteranceId, "interrupted" to interrupted))
                    }
                }
            }
        })
    }

    private fun executeSpeakText(text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return

        // Clear previous active utterances on fresh speech request
        activeUtteranceIds.clear()

        val chunks = splitTextIntoSpeechChunks(trimmed)
        for ((index, chunk) in chunks.withIndex()) {
            val utteranceId = "siribot_speech_${System.currentTimeMillis()}_$index"
            activeUtteranceIds.add(utteranceId)
            val queueMode = if (index == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
            val status = textToSpeech?.speak(chunk, queueMode, null, utteranceId)
            if (status != TextToSpeech.SUCCESS) {
                Log.e(TAG, "[TTS ERROR] textToSpeech.speak() returned error $status for utterance $utteranceId")
                activeUtteranceIds.remove(utteranceId)
            }
        }
        if (activeUtteranceIds.isEmpty()) {
            mainHandler.post {
                ttsMethodChannel?.invokeMethod("onTtsDone", mapOf("finished" to true))
            }
        }
    }

    private fun splitTextIntoSpeechChunks(text: String): List<String> {
        if (text.length <= 1000) return listOf(text)

        val sentences = text.split(Regex("(?<=[.!?])\\s+"))
        val result = mutableListOf<String>()
        var currentChunk = StringBuilder()

        for (sentence in sentences) {
            if (currentChunk.length + sentence.length + 1 > 1000 && currentChunk.isNotEmpty()) {
                result.add(currentChunk.toString().trim())
                currentChunk = StringBuilder()
            }
            if (currentChunk.isNotEmpty()) {
                currentChunk.append(" ")
            }
            currentChunk.append(sentence)
        }
        if (currentChunk.isNotEmpty()) {
            result.add(currentChunk.toString().trim())
        }
        return if (result.isEmpty()) listOf(text) else result
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        val cachedEngine = FlutterEngineCache.getInstance().get(ENGINE_CACHE_ID)
        if (cachedEngine != null) {
            Log.i(TAG, "[MainActivity] provideFlutterEngine: Reusing cached FlutterEngine ($ENGINE_CACHE_ID)")
            return cachedEngine
        }
        Log.i(TAG, "[MainActivity] provideFlutterEngine: No cached engine found; letting Flutter create one")
        return super.provideFlutterEngine(context)
    }

    override fun shouldDestroyEngineWithHost(): Boolean {
        val keepAlive = SiriBotBackgroundService.isRunning
        Log.i(TAG, "[MainActivity] shouldDestroyEngineWithHost() checked: serviceRunning=$keepAlive -> shouldDestroy=${!keepAlive}")
        return !keepAlive
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Log.i(TAG, "[Engine] Configuring FlutterEngine with audio & background channels")

        // Use applicationContext in long-lived channel handlers to avoid retaining a destroyed Activity
        val appContext = applicationContext

        // Cache this engine so it survives activity detachment
        FlutterEngineCache.getInstance().put(ENGINE_CACHE_ID, flutterEngine)

        // Setup EventChannel for streaming audio bytes to Flutter
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    Log.i(TAG, "[EventChannel] onListen() registered by Flutter. Directing to NativeAudioRecordManager.")
                    NativeAudioRecordManager.setEventSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    Log.i(TAG, "[EventChannel] onCancel() called by Flutter.")
                    NativeAudioRecordManager.setEventSink(null)
                    if (!SiriBotBackgroundService.isRunning) {
                        NativeAudioRecordManager.stopRecording()
                    }
                }
            })

        // Setup MethodChannel for audio control commands
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkPermission" -> {
                        val hasPerm = ContextCompat.checkSelfPermission(
                            appContext,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        Log.i(TAG, "[MethodChannel] checkPermission result: $hasPerm")
                        result.success(hasPerm)
                    }
                    "requestPermission" -> {
                        val hasPerm = ContextCompat.checkSelfPermission(
                            appContext,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        Log.i(TAG, "[MethodChannel] requestPermission called (already granted: $hasPerm)")
                        if (hasPerm) {
                            result.success("granted")
                        } else {
                            val activity = activeActivityRef?.get()
                            if (activity == null || activity.isFinishing || activity.isDestroyed) {
                                result.error("NO_ACTIVITY", "No active Activity available to request microphone permission", null)
                            } else {
                                activity.pendingPermissionResult = result
                                activity.pendingRequestedPermission = Manifest.permission.RECORD_AUDIO
                                ActivityCompat.requestPermissions(
                                    activity,
                                    arrayOf(Manifest.permission.RECORD_AUDIO),
                                    PERMISSION_REQUEST_CODE
                                )
                            }
                        }
                    }
                    "checkAndroidPermission" -> {
                        val permKey = call.argument<String>("permission") ?: ""
                        val manifestPerm = mapToolPermission(permKey)
                        if (manifestPerm == null) {
                            result.error("UNSUPPORTED_PERMISSION", "Unsupported permission: $permKey", null)
                        } else {
                            val hasPerm = ContextCompat.checkSelfPermission(
                                appContext,
                                manifestPerm
                            ) == PackageManager.PERMISSION_GRANTED
                            result.success(hasPerm)
                        }
                    }
                    "requestAndroidPermission" -> {
                        val permKey = call.argument<String>("permission") ?: ""
                        val manifestPerm = mapToolPermission(permKey)
                        if (manifestPerm == null) {
                            result.error("UNSUPPORTED_PERMISSION", "Unsupported permission: $permKey", null)
                        } else {
                            val hasPerm = ContextCompat.checkSelfPermission(
                                appContext,
                                manifestPerm
                            ) == PackageManager.PERMISSION_GRANTED
                            if (hasPerm) {
                                result.success("granted")
                            } else {
                                val activity = activeActivityRef?.get()
                                if (activity == null || activity.isFinishing || activity.isDestroyed) {
                                    result.error("NO_ACTIVITY", "No active Activity available to request permission", null)
                                } else if (activity.pendingPermissionResult != null) {
                                    result.error("PERMISSION_IN_PROGRESS", "Another permission request is already in progress", null)
                                } else {
                                    activity.pendingPermissionResult = result
                                    activity.pendingRequestedPermission = manifestPerm
                                    ActivityCompat.requestPermissions(
                                        activity,
                                        arrayOf(manifestPerm),
                                        PERMISSION_REQUEST_CODE
                                    )
                                }
                            }
                        }
                    }
                    "startStream" -> {
                        val sampleRate = call.argument<Int>("sampleRate") ?: 16000
                        val chunkSizeBytes = call.argument<Int>("chunkSizeBytes") ?: 3200
                        val requestedSource = call.argument<String>("audioSource") ?: "MIC"
                        Log.i(TAG, "[MethodChannel] startStream received: sampleRate=$sampleRate Hz, chunkSizeBytes=$chunkSizeBytes bytes, requestedSource=$requestedSource")
                        NativeAudioRecordManager.startRecording(
                            applicationContext,
                            sampleRate,
                            chunkSizeBytes,
                            requestedSource,
                            onSuccess = { result.success(null) },
                            onError = { code, msg -> result.error(code, msg, null) }
                        )
                    }
                    "stopStream" -> {
                        Log.i(TAG, "[MethodChannel] stopStream received")
                        NativeAudioRecordManager.stopRecording()
                        result.success(null)
                    }
                    "cancelStream" -> {
                        Log.i(TAG, "[MethodChannel] cancelStream received")
                        NativeAudioRecordManager.stopRecording()
                        result.success(null)
                    }
                    "getAppStorageDir" -> {
                        val path = applicationContext.filesDir.absolutePath
                        Log.i(TAG, "[MethodChannel] getAppStorageDir: $path")
                        result.success(path)
                    }
                    "logDiagnostic" -> {
                        val message = call.argument<String>("message") ?: ""
                        Log.i(TAG, message)
                        result.success(null)
                    }
                    else -> {
                        Log.w(TAG, "[MethodChannel] Method not implemented: ${call.method}")
                        result.notImplemented()
                    }
                }
            }

        // Dedicated MethodChannel for 24kHz Gemini Live PCM playback
        val liveAudioChan = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIVE_AUDIO_CHANNEL)
        NativeAudioTrackPlayer.onPlaybackError = { errMsg ->
            mainHandler.post {
                liveAudioChan.invokeMethod("onPlaybackError", mapOf("message" to errMsg))
            }
        }
        liveAudioChan.setMethodCallHandler { call, result ->
                when (call.method) {
                    "startLivePlayback" -> {
                        val started = NativeAudioTrackPlayer.start()
                        if (!started) {
                            result.error("AUDIO_TRACK_INIT_FAILED", "Failed to initialize 24kHz AudioTrack", null)
                        } else {
                            result.success(true)
                        }
                    }
                    "writeLivePcm" -> {
                        val bytes = call.argument<ByteArray>("pcm")
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(false)
                        } else {
                            val ok = NativeAudioTrackPlayer.writePcm(bytes)
                            result.success(ok)
                        }
                    }
                    "stopLivePlayback" -> {
                        NativeAudioTrackPlayer.stopAndFlush()
                        result.success(true)
                    }
                    "releaseLivePlayback" -> {
                        NativeAudioTrackPlayer.release()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // Dedicated MethodChannel for TTS to avoid handler collisions on background_service
        val ttsChan = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TTS_CHANNEL)
        ttsMethodChannel = ttsChan
        ttsChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    if (text.isNotEmpty()) {
                        if (isTtsReady && textToSpeech != null) {
                            executeSpeakText(text)
                        } else {
                            synchronized(pendingSpeechQueue) {
                                pendingSpeechQueue.add(text)
                            }
                            initTextToSpeech()
                        }
                    }
                    result.success(true)
                }
                "stopTts" -> {
                    synchronized(pendingSpeechQueue) {
                        pendingSpeechQueue.clear()
                    }
                    activeUtteranceIds.clear()
                    textToSpeech?.stop()
                    mainHandler.post {
                        ttsMethodChannel?.invokeMethod("onTtsDone", mapOf("stopped" to true))
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // Setup MethodChannel for Background Service & Permissions control
        val bgChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BG_METHOD_CHANNEL)
        bgMethodChannel = bgChannel
        bgChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "isServiceRunning" -> {
                        val running = SiriBotBackgroundService.isRunning
                        result.success(running)
                    }
                    "startBackgroundService" -> {
                        try {
                            Log.i(TAG, "[BgMethodChannel] startBackgroundService requested")
                            val serviceIntent = Intent(this, SiriBotBackgroundService::class.java).apply {
                                action = SiriBotBackgroundService.ACTION_START
                            }
                            ContextCompat.startForegroundService(this, serviceIntent)
                            // Save preference
                            getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE)
                                .edit()
                                .putBoolean("background_listening_enabled", true)
                                .apply()
                            result.success(true)
                        } catch (e: Exception) {
                            Log.e(TAG, "[BgMethodChannel] Error starting foreground service: ${e.message}")
                            result.error("SERVICE_START_FAILED", e.message, null)
                        }
                    }
                    "stopBackgroundService" -> {
                        try {
                            Log.i(TAG, "[BgMethodChannel] stopBackgroundService requested")
                            FloatingOverlayManager.hideOverlay()
                            val serviceIntent = Intent(this, SiriBotBackgroundService::class.java).apply {
                                action = SiriBotBackgroundService.ACTION_STOP
                            }
                            startService(serviceIntent)
                            // Save preference
                            getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE)
                                .edit()
                                .putBoolean("background_listening_enabled", false)
                                .apply()
                            result.success(true)
                        } catch (e: Exception) {
                            Log.e(TAG, "[BgMethodChannel] Error stopping foreground service: ${e.message}")
                            result.error("SERVICE_STOP_FAILED", e.message, null)
                        }
                    }
                    "checkNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            val granted = ContextCompat.checkSelfPermission(
                                this,
                                Manifest.permission.POST_NOTIFICATIONS
                            ) == PackageManager.PERMISSION_GRANTED
                            result.success(granted)
                        } else {
                            result.success(true)
                        }
                    }
                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            val granted = ContextCompat.checkSelfPermission(
                                appContext,
                                Manifest.permission.POST_NOTIFICATIONS
                            ) == PackageManager.PERMISSION_GRANTED
                            if (granted) {
                                result.success("granted")
                            } else {
                                val activity = activeActivityRef?.get()
                                if (activity == null || activity.isFinishing || activity.isDestroyed) {
                                    result.error("NO_ACTIVITY", "No active Activity available to request notification permission", null)
                                } else {
                                    activity.pendingNotificationResult = result
                                    ActivityCompat.requestPermissions(
                                        activity,
                                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                        NOTIFICATION_PERMISSION_REQUEST_CODE
                                    )
                                }
                            }
                        } else {
                            result.success("granted")
                        }
                    }
                    "checkOverlayPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            val canDraw = Settings.canDrawOverlays(this)
                            result.success(canDraw)
                        } else {
                            result.success(true)
                        }
                    }
                    "requestOverlayPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                    Uri.parse("package:$packageName")
                                )
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                Log.e(TAG, "[BgMethodChannel] Error opening overlay settings: ${e.message}")
                                result.error("OVERLAY_INTENT_FAILED", e.message, null)
                            }
                        } else {
                            result.success(true)
                        }
                    }
                    "getSavedPreference" -> {
                        val key = call.argument<String>("key") ?: "background_listening_enabled"
                        val value = getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE)
                            .getBoolean(key, false)
                        result.success(value)
                    }
                    "setSavedPreference" -> {
                        val key = call.argument<String>("key") ?: "background_listening_enabled"
                        val value = call.argument<Boolean>("value") ?: false
                        getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE)
                            .edit()
                            .putBoolean(key, value)
                            .apply()
                        result.success(true)
                    }
                    "getSavedStringPreference" -> {
                        val key = call.argument<String>("key") ?: ""
                        val value = getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE)
                            .getString(key, null)
                        result.success(value)
                    }
                    "setSavedStringPreference" -> {
                        val key = call.argument<String>("key") ?: ""
                        val value = call.argument<String>("value")
                        val editor = getSharedPreferences("siribot_prefs", Context.MODE_PRIVATE).edit()
                        if (value != null) {
                            editor.putString(key, value)
                        } else {
                            editor.remove(key)
                        }
                        editor.apply()
                        result.success(true)
                    }
                    "openAppSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.fromParts("package", packageName, null)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("APP_SETTINGS_FAILED", e.message, null)
                        }
                    }
                    "speak" -> {
                        val text = call.argument<String>("text") ?: ""
                        if (text.isNotEmpty()) {
                            if (isTtsReady && textToSpeech != null) {
                                executeSpeakText(text)
                            } else {
                                synchronized(pendingSpeechQueue) {
                                    pendingSpeechQueue.add(text)
                                }
                                initTextToSpeech()
                            }
                        }
                        result.success(true)
                    }
                    "stopTts" -> {
                        activeUtteranceIds.clear()
                        synchronized(pendingSpeechQueue) {
                            pendingSpeechQueue.clear()
                        }
                        textToSpeech?.stop()
                        mainHandler.post {
                            ttsMethodChannel?.invokeMethod("onTtsDone", mapOf("stopped" to true))
                        }
                        result.success(true)
                    }
                    "openApp" -> {
                        val appName = call.argument<String>("appName") ?: ""
                        val explicitPackage = call.argument<String>("packageName")
                        val stayInForeground = call.argument<Boolean>("stayInForeground") ?: false
                        val launchResult = resolveAndLaunchApp(appName, explicitPackage, stayInForeground)
                        result.success(launchResult)
                    }
                    "openUrl" -> {
                        val rawUrl = call.argument<String>("url")?.trim() ?: ""
                        if (rawUrl.startsWith("https://") || rawUrl.startsWith("http://")) {
                            try {
                                val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                startActivity(viewIntent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.success(false)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    "isAppInstalled" -> {
                        val pkg = call.argument<String>("packageName") ?: ""
                        val installed = try {
                            packageManager.getPackageInfo(pkg, 0)
                            true
                        } catch (_: Exception) {
                            packageManager.getLaunchIntentForPackage(pkg) != null
                        }
                        result.success(installed)
                    }
                    "callContact" -> {
                        val target = call.argument<String>("targetName") ?: ""
                        val phoneNumber = call.argument<String>("phoneNumber")
                        try {
                            val rawSource = if (!phoneNumber.isNullOrBlank()) phoneNumber else target
                            val numberToDial = rawSource.filter { it.isDigit() || it == '+' }
                            if (numberToDial.isEmpty()) {
                                result.success(mapOf(
                                    "success" to false,
                                    "target" to target,
                                    "message" to "No phone number found for ${if (target.isNotBlank()) target else "that contact"}."
                                ))
                            } else {
                                val hasCallPermission = ContextCompat.checkSelfPermission(
                                    this,
                                    Manifest.permission.CALL_PHONE
                                ) == PackageManager.PERMISSION_GRANTED
                                val action = if (hasCallPermission) Intent.ACTION_CALL else Intent.ACTION_DIAL
                                val callIntent = Intent(action, Uri.parse("tel:$numberToDial")).apply {
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                if (callIntent.resolveActivity(packageManager) == null) {
                                    result.success(mapOf(
                                        "success" to false,
                                        "target" to target,
                                        "message" to "No phone dialer app is available on this device."
                                    ))
                                } else {
                                    startActivity(callIntent)
                                    val label = if (target.isNotBlank()) target else numberToDial
                                    result.success(mapOf(
                                        "success" to true,
                                        "target" to target,
                                        "phoneNumber" to numberToDial,
                                        "directCall" to hasCallPermission,
                                        "requiresUserAction" to !hasCallPermission,
                                        "message" to if (hasCallPermission) {
                                            "Calling $label ($numberToDial)."
                                        } else {
                                            "Opened dialer for $label ($numberToDial). Tap call to dial."
                                        }
                                    ))
                                }
                            }
                        } catch (e: Exception) {
                            result.success(mapOf("success" to false, "message" to "Failed to place call: ${e.message}"))
                        }
                    }
                    "sendMessage" -> {
                        val target = call.argument<String>("targetName") ?: ""
                        val phoneNumber = call.argument<String>("phoneNumber")
                        val message = call.argument<String>("message") ?: ""
                        val app = call.argument<String>("app")?.lowercase()
                        try {
                            val rawRecipient = if (!phoneNumber.isNullOrBlank()) phoneNumber else target
                            val dialDigits = rawRecipient.filter { it.isDigit() || it == '+' }
                            val waDigits = dialDigits.filter { it.isDigit() }
                            val displayTarget = if (target.isNotBlank()) target else rawRecipient
                            if (app == "whatsapp") {
                                if (waDigits.isEmpty()) {
                                    result.success(mapOf(
                                        "success" to false,
                                        "message" to "No phone number found for $displayTarget on WhatsApp."
                                    ))
                                } else {
                                    val waIntent = Intent(Intent.ACTION_VIEW).apply {
                                        data = Uri.parse("https://api.whatsapp.com/send?phone=$waDigits&text=${Uri.encode(message)}")
                                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                    }
                                    if (waIntent.resolveActivity(packageManager) == null) {
                                        result.success(mapOf(
                                            "success" to false,
                                            "message" to "WhatsApp or a compatible browser is not available on this device."
                                        ))
                                    } else {
                                        startActivity(waIntent)
                                        result.success(mapOf(
                                            "success" to true,
                                            "target" to displayTarget,
                                            "phoneNumber" to dialDigits,
                                            "requiresUserAction" to true,
                                            "message" to "Prepared WhatsApp message to $displayTarget. Please review and tap Send."
                                        ))
                                    }
                                }
                            } else {
                                if (dialDigits.isEmpty()) {
                                    result.success(mapOf(
                                        "success" to false,
                                        "message" to "No phone number found for $displayTarget."
                                    ))
                                } else {
                                    val smsIntent = Intent(Intent.ACTION_SENDTO).apply {
                                        data = Uri.parse("smsto:$dialDigits")
                                        putExtra("sms_body", message)
                                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                    }
                                    if (smsIntent.resolveActivity(packageManager) == null) {
                                        result.success(mapOf(
                                            "success" to false,
                                            "message" to "No SMS app is available on this device."
                                        ))
                                    } else {
                                        startActivity(smsIntent)
                                        result.success(mapOf(
                                            "success" to true,
                                            "target" to displayTarget,
                                            "phoneNumber" to dialDigits,
                                            "requiresUserAction" to true,
                                            "message" to "Prepared SMS to $displayTarget ($dialDigits). Please tap Send to deliver."
                                        ))
                                    }
                                }
                            }
                        } catch (e: Exception) {
                            result.success(mapOf("success" to false, "message" to "Failed to prepare message: ${e.message}"))
                        }
                    }
                    "composeEmail" -> {
                        val recipient = call.argument<String>("recipient")?.trim() ?: ""
                        val subject = call.argument<String>("subject")?.trim() ?: ""
                        val body = call.argument<String>("body")?.trim() ?: ""
                        val preferredApp = call.argument<String>("app")?.trim() ?: ""
                        if (recipient.isEmpty()) {
                            result.success(mapOf(
                                "success" to false,
                                "message" to "Recipient email address is required."
                            ))
                            return@setMethodCallHandler
                        }
                        try {
                            val builder = StringBuilder("mailto:")
                            builder.append(Uri.encode(recipient))
                            val queryParams = mutableListOf<String>()
                            if (subject.isNotEmpty()) {
                                queryParams.add("subject=${Uri.encode(subject)}")
                            }
                            if (body.isNotEmpty()) {
                                queryParams.add("body=${Uri.encode(body)}")
                            }
                            if (queryParams.isNotEmpty()) {
                                builder.append("?").append(queryParams.joinToString("&"))
                            }
                            val mailUri = Uri.parse(builder.toString())
                            val mailIntent = Intent(Intent.ACTION_SENDTO, mailUri).apply {
                                putExtra(Intent.EXTRA_EMAIL, arrayOf(recipient))
                                putExtra(Intent.EXTRA_SUBJECT, subject)
                                putExtra(Intent.EXTRA_TEXT, body)
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            }

                            // Verify intent resolution before attempting launch
                            val candidateActivities = packageManager.queryIntentActivities(
                                Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:")),
                                PackageManager.MATCH_DEFAULT_ONLY
                            )
                            if (candidateActivities.isEmpty()) {
                                Log.w(TAG, "[composeEmail] No email client resolved on device")
                                result.success(mapOf(
                                    "success" to false,
                                    "noClient" to true,
                                    "recipient" to recipient,
                                    "subject" to subject,
                                    "body" to body,
                                    "message" to "No email client is installed on your device. Please install Gmail or another email app to send emails."
                                ))
                                return@setMethodCallHandler
                            }

                            // If Gmail is requested or available as system mail client, target it
                            val isGmailTarget = preferredApp.equals("gmail", ignoreCase = true) ||
                                packageManager.getLaunchIntentForPackage("com.google.android.gm") != null
                            if (isGmailTarget) {
                                mailIntent.setPackage("com.google.android.gm")
                            }

                            if (mailIntent.resolveActivity(packageManager) != null) {
                                startActivity(mailIntent)
                            } else {
                                mailIntent.setPackage(null)
                                startActivity(Intent.createChooser(mailIntent, "Send email with...").apply {
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                })
                            }

                            result.success(mapOf(
                                "success" to true,
                                "requiresUserAction" to true,
                                "recipient" to recipient,
                                "subject" to subject,
                                "body" to body,
                                "message" to "Prepared email to $recipient in your email app. Please review and tap send."
                            ))
                        } catch (e: Exception) {
                            Log.e(TAG, "[composeEmail] Error: ${e.message}")
                            result.success(mapOf(
                                "success" to false,
                                "message" to "Failed to open email composer: ${e.message}"
                            ))
                        }
                    }
                    "playMedia" -> {
                        val mediaQuery = call.argument<String>("mediaQuery") ?: ""
                        val requestedApp = call.argument<String>("app")?.lowercase()?.trim() ?: ""
                        Log.i(TAG, "[playMedia] Invoking native playMedia query=$mediaQuery, app=$requestedApp")
                        try {
                            if (requestedApp == "spotify") {
                                val spotifyIntent = Intent(Intent.ACTION_VIEW, Uri.parse("spotify:search:${Uri.encode(mediaQuery)}")).apply {
                                    setPackage("com.spotify.music")
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                if (spotifyIntent.resolveActivity(packageManager) != null) {
                                    startActivity(spotifyIntent)
                                    result.success(mapOf(
                                        "success" to true,
                                        "app" to "spotify",
                                        "query" to mediaQuery,
                                        "message" to "Opened Spotify search results for \"$mediaQuery\". Please tap the track you would like to play.",
                                        "isSearchResults" to true,
                                        "requiresUserAction" to true
                                    ))
                                } else {
                                    result.success(mapOf(
                                        "success" to false,
                                        "app" to "spotify",
                                        "query" to mediaQuery,
                                        "message" to "Spotify is not installed on this device."
                                    ))
                                }
                            } else {
                                val searchUri = Uri.parse("https://www.youtube.com/results?search_query=${Uri.encode(mediaQuery)}")
                                val ytIntent = Intent(Intent.ACTION_VIEW, searchUri).apply {
                                    setPackage("com.google.android.youtube")
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                try {
                                    startActivity(ytIntent)
                                } catch (e2: Exception) {
                                    Log.w(TAG, "[playMedia] YouTube package launch failed: ${e2.message}, falling back to browser")
                                    val webIntent = Intent(Intent.ACTION_VIEW, searchUri).apply {
                                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                    }
                                    startActivity(webIntent)
                                }
                                result.success(mapOf(
                                    "success" to true,
                                    "app" to "youtube",
                                    "query" to mediaQuery,
                                    "message" to "Opened YouTube search results for \"$mediaQuery\". Please tap the video you would like to play.",
                                    "isSearchResults" to true,
                                    "requiresUserAction" to true
                                ))
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "[playMedia] Failed to play media: ${e.message}")
                            result.success(mapOf("success" to false, "message" to "Failed to play media: ${e.message}"))
                        }
                    }
                    "controlActiveMedia" -> {
                        val action = call.argument<String>("action") ?: "play_pause"
                        val bridge = MediaSessionBridge(this)
                        val res = bridge.controlActiveMedia(action)
                        result.success(res)
                    }
                    "isNotificationAccessGranted" -> {
                        val bridge = MediaSessionBridge(this)
                        result.success(bridge.isNotificationAccessGranted())
                    }
                    "openNotificationListenerSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            Log.e(TAG, "[openNotificationListenerSettings] Failed: ${e.message}")
                            result.error("SETTINGS_INTENT_FAILED", e.message, null)
                        }
                    }
                    "replyToNotification" -> {
                        val targetPackage = call.argument<String>("packageName") ?: ""
                        val replyText = call.argument<String>("message") ?: ""
                        val res = NotificationListenerBridge.replyToActiveNotification(targetPackage, replyText)
                        result.success(res)
                    }
                    "setAlarm" -> {
                        val hour = call.argument<Int>("hour")
                        val minutes = call.argument<Int>("minutes") ?: 0
                        val label = call.argument<String>("label")?.trim()
                        val skipUi = call.argument<Boolean>("skipUi") ?: false
                        if (hour == null || hour !in 0..23 || minutes !in 0..59) {
                            result.success(mapOf(
                                "success" to false,
                                "message" to "Invalid alarm time. Hour must be 0-23 and minutes 0-59."
                            ))
                        } else {
                            try {
                                val alarmIntent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
                                    putExtra(AlarmClock.EXTRA_HOUR, hour)
                                    putExtra(AlarmClock.EXTRA_MINUTES, minutes)
                                    putExtra(AlarmClock.EXTRA_SKIP_UI, skipUi)
                                    if (!label.isNullOrEmpty()) {
                                        putExtra(AlarmClock.EXTRA_MESSAGE, label)
                                    }
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                if (alarmIntent.resolveActivity(packageManager) == null) {
                                    result.success(mapOf("success" to false, "message" to "No alarm clock app is available on this device."))
                                } else {
                                    startActivity(alarmIntent)
                                    val period = if (hour >= 12) "PM" else "AM"
                                    val displayHour = if (hour == 0 || hour == 12) 12 else hour % 12
                                    val displayMinutes = String.format("%02d", minutes)
                                    val formattedTime = "$displayHour:$displayMinutes $period"
                                    result.success(mapOf(
                                        "success" to true,
                                        "hour" to hour,
                                        "minutes" to minutes,
                                        "label" to (label ?: ""),
                                        "formattedTime" to formattedTime,
                                        "requiresUserAction" to !skipUi,
                                        "message" to "Your alarm has been set for $formattedTime${if (!label.isNullOrEmpty()) " ($label)" else ""}."
                                    ))
                                }
                            } catch (e: Exception) {
                                result.success(mapOf("success" to false, "message" to "Failed to set alarm: ${e.message}"))
                            }
                        }
                    }
                    "cancelAlarm" -> {
                        val hour = call.argument<Int>("hour")
                        val minutes = call.argument<Int>("minutes")
                        val label = call.argument<String>("label")?.trim()
                        try {
                            val dismissIntent = Intent(AlarmClock.ACTION_DISMISS_ALARM).apply {
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                if (hour != null && hour in 0..23) {
                                    putExtra(AlarmClock.EXTRA_ALARM_SEARCH_MODE, AlarmClock.ALARM_SEARCH_MODE_TIME)
                                    putExtra(AlarmClock.EXTRA_HOUR, hour)
                                    putExtra(AlarmClock.EXTRA_MINUTES, (minutes ?: 0).coerceIn(0, 59))
                                } else if (!label.isNullOrEmpty()) {
                                    putExtra(AlarmClock.EXTRA_ALARM_SEARCH_MODE, AlarmClock.ALARM_SEARCH_MODE_LABEL)
                                    putExtra(AlarmClock.EXTRA_MESSAGE, label)
                                } else {
                                    putExtra(AlarmClock.EXTRA_ALARM_SEARCH_MODE, AlarmClock.ALARM_SEARCH_MODE_NEXT)
                                }
                            }
                            if (dismissIntent.resolveActivity(packageManager) != null) {
                                startActivity(dismissIntent)
                                result.success(mapOf(
                                    "success" to true,
                                    "requiresUserAction" to true,
                                    "message" to "Opened alarm dismissal in Clock. Please confirm if multiple alarms match."
                                ))
                            } else {
                                val showIntent = Intent(AlarmClock.ACTION_SHOW_ALARMS).apply {
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                startActivity(showIntent)
                                result.success(mapOf(
                                    "success" to false,
                                    "requiresUserAction" to true,
                                    "message" to "Direct alarm cancellation is not supported by the Clock app; opened your alarms list instead."
                                ))
                            }
                        } catch (e: Exception) {
                            result.success(mapOf("success" to false, "message" to "Failed to cancel alarm: ${e.message}"))
                        }
                    }
                    "showAlarms" -> {
                        try {
                            val showIntent = Intent(AlarmClock.ACTION_SHOW_ALARMS).apply {
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            }
                            startActivity(showIntent)
                            result.success(mapOf("success" to true, "requiresUserAction" to true, "message" to "Opened alarms"))
                        } catch (e: Exception) {
                            result.success(mapOf("success" to false, "message" to "Failed to show alarms: ${e.message}"))
                        }
                    }
                    "controlDevice" -> {
                        val settingName = call.argument<String>("settingName")?.lowercase() ?: ""
                        try {
                            val intent = when (settingName) {
                                "wifi" -> Intent(Settings.ACTION_WIFI_SETTINGS)
                                "bluetooth" -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                                "camera" -> Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA)
                                "display", "screen" -> Intent(Settings.ACTION_DISPLAY_SETTINGS)
                                "sound", "volume" -> Intent(Settings.ACTION_SOUND_SETTINGS)
                                else -> Intent(Settings.ACTION_SETTINGS)
                            }.apply {
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            }
                            startActivity(intent)
                            result.success(mapOf(
                                "success" to true,
                                "feature" to settingName,
                                "requiresUserAction" to true,
                                "message" to "Opened $settingName settings for you. Android requires changing this setting manually."
                            ))
                        } catch (e: Exception) {
                            result.success(mapOf("success" to false, "message" to "Failed to open settings: ${e.message}"))
                        }
                    }
                    "searchContacts" -> {
                        val nameQuery = call.argument<String>("name") ?: ""
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
                            result.success(mapOf(
                                "success" to false,
                                "permissionRequired" to "READ_CONTACTS",
                                "message" to "Contacts permission is required to search contacts on this device."
                            ))
                        } else {
                            Thread {
                                val contactsList = mutableListOf<Map<String, String>>()
                                try {
                                    val seenKeys = mutableSetOf<String>()
                                    val cursor = contentResolver.query(
                                        ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                                        arrayOf(
                                            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                                            ContactsContract.CommonDataKinds.Phone.NUMBER
                                        ),
                                        "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?",
                                        arrayOf("%$nameQuery%"),
                                        null
                                    )
                                    cursor?.use {
                                        val nameIdx = it.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                                        val numIdx = it.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                                        while (it.moveToNext() && contactsList.size < 10) {
                                            val name = if (nameIdx >= 0) it.getString(nameIdx)?.trim() ?: "" else ""
                                            val number = if (numIdx >= 0) it.getString(numIdx)?.trim() ?: "" else ""
                                            val digits = number.filter { ch -> ch.isDigit() }
                                            val tail = if (digits.length > 10) digits.takeLast(10) else digits
                                            val dedupeKey = "${name.lowercase()}|$tail"
                                            if (name.isNotEmpty() && number.isNotEmpty() && seenKeys.add(dedupeKey)) {
                                                contactsList.add(mapOf("name" to name, "phoneNumber" to number))
                                            }
                                        }
                                    }

                                    // Phonetic / fuzzy fallback when exact substring search finds nothing (e.g. "Saranaya" -> "Saranya")
                                    if (contactsList.isEmpty() && nameQuery.trim().isNotEmpty()) {
                                        val scored = mutableListOf<Pair<Int, Map<String, String>>>()
                                        val normQuery = normalizeContactName(nameQuery)
                                        val allCursor = contentResolver.query(
                                            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                                            arrayOf(
                                                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                                                ContactsContract.CommonDataKinds.Phone.NUMBER
                                            ),
                                            null,
                                            null,
                                            null
                                        )
                                        allCursor?.use {
                                            val nameIdx = it.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                                            val numIdx = it.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                                            while (it.moveToNext()) {
                                                val name = if (nameIdx >= 0) it.getString(nameIdx)?.trim() ?: "" else ""
                                                val number = if (numIdx >= 0) it.getString(numIdx)?.trim() ?: "" else ""
                                                if (name.isEmpty() || number.isEmpty()) continue
                                                val digits = number.filter { ch -> ch.isDigit() }
                                                val tail = if (digits.length > 10) digits.takeLast(10) else digits
                                                val dedupeKey = "${name.lowercase()}|$tail"
                                                if (!seenKeys.add(dedupeKey)) continue

                                                val normName = normalizeContactName(name)
                                                val bestDist = bestContactDistance(normQuery, normName)
                                                val maxAllowed = if (normQuery.length <= 4) 1 else 2
                                                if (normName.contains(normQuery) || normQuery.contains(normName) || bestDist <= maxAllowed) {
                                                    scored.add(Pair(bestDist, mapOf("name" to name, "phoneNumber" to number)))
                                                }
                                            }
                                        }
                                        scored.sortBy { it.first }
                                        for (item in scored.take(5)) {
                                            contactsList.add(item.second)
                                        }
                                    }
                                    val payload = mapOf(
                                        "success" to true,
                                        "query" to nameQuery,
                                        "contacts" to contactsList,
                                        "count" to contactsList.size,
                                        "message" to if (contactsList.isEmpty()) "No contacts found matching '$nameQuery'" else "Found ${contactsList.size} contacts matching '$nameQuery'"
                                    )
                                    Handler(Looper.getMainLooper()).post { result.success(payload) }
                                } catch (e: Exception) {
                                    val errPayload = mapOf(
                                        "success" to false,
                                        "message" to "Failed to search contacts: ${e.message}"
                                    )
                                    Handler(Looper.getMainLooper()).post { result.success(errPayload) }
                                }
                            }.start()
                        }
                    }
                    "toggleFlashlight" -> {
                        val targetState = call.argument<Boolean>("state") ?: !isFlashlightOn
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                val cameraManager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
                                val cameraId = cameraManager.cameraIdList.firstOrNull() ?: "0"
                                cameraManager.setTorchMode(cameraId, targetState)
                                isFlashlightOn = targetState
                                result.success(mapOf(
                                    "success" to true,
                                    "state" to targetState,
                                    "message" to "Flashlight turned ${if (targetState) "on" else "off"}"
                                ))
                            } else {
                                result.success(mapOf(
                                    "success" to false,
                                    "message" to "Flashlight control requires Android 6.0+"
                                ))
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "[toggleFlashlight] Error: ${e.message}")
                            result.success(mapOf("success" to false, "message" to "Failed to toggle flashlight: ${e.message}"))
                        }
                    }
                    "setVolume" -> {
                        val volumePercent = call.argument<Int>("volumePercent")
                        val streamName = call.argument<String>("stream")?.lowercase() ?: "music"
                        val delta = call.argument<Int>("delta")
                        try {
                            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val streamType = when (streamName) {
                                "ring", "ringer" -> AudioManager.STREAM_RING
                                "alarm" -> AudioManager.STREAM_ALARM
                                "notification" -> AudioManager.STREAM_NOTIFICATION
                                "voice", "call" -> AudioManager.STREAM_VOICE_CALL
                                else -> AudioManager.STREAM_MUSIC
                            }
                            val maxVol = audioManager.getStreamMaxVolume(streamType)
                            val currentVol = audioManager.getStreamVolume(streamType)
                            if (volumePercent == null && delta == null) {
                                result.success(mapOf(
                                    "success" to false,
                                    "stream" to streamName,
                                    "message" to "Please specify a volume percentage (0-100) or adjustment amount."
                                ))
                            } else {
                                val targetVol = if (volumePercent != null) {
                                    val clampedPercent = volumePercent.coerceIn(0, 100)
                                    (maxVol * clampedPercent) / 100
                                } else {
                                    (currentVol + delta!!).coerceIn(0, maxVol)
                                }
                                audioManager.setStreamVolume(streamType, targetVol, AudioManager.FLAG_SHOW_UI)
                                val currentPercent = if (maxVol > 0) (targetVol * 100) / maxVol else 0
                                result.success(mapOf(
                                    "success" to true,
                                    "stream" to streamName,
                                    "volumeLevel" to targetVol,
                                    "maxVolume" to maxVol,
                                    "volumePercent" to currentPercent,
                                    "message" to "Volume set to $currentPercent%"
                                ))
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "[setVolume] Error: ${e.message}")
                            result.success(mapOf("success" to false, "message" to "Failed to set volume: ${e.message}"))
                        }
                    }
                    "setTimer" -> {
                        val seconds = call.argument<Int>("seconds") ?: 60
                        val message = call.argument<String>("message") ?: "Timer"
                        val skipUi = call.argument<Boolean>("skipUi") ?: false
                        try {
                            val timerIntent = Intent(AlarmClock.ACTION_SET_TIMER).apply {
                                putExtra(AlarmClock.EXTRA_LENGTH, seconds)
                                putExtra(AlarmClock.EXTRA_MESSAGE, message)
                                putExtra(AlarmClock.EXTRA_SKIP_UI, skipUi)
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            }
                            startActivity(timerIntent)
                            val minutes = seconds / 60
                            val remainingSecs = seconds % 60
                            val timeDisplay = if (minutes > 0 && remainingSecs > 0) {
                                "$minutes minute${if (minutes > 1) "s" else ""} and $remainingSecs second${if (remainingSecs > 1) "s" else ""}"
                            } else if (minutes > 0) {
                                "$minutes minute${if (minutes > 1) "s" else ""}"
                            } else {
                                "$seconds second${if (seconds > 1) "s" else ""}"
                            }
                            result.success(mapOf(
                                "success" to true,
                                "seconds" to seconds,
                                "message" to "Timer set for $timeDisplay"
                            ))
                        } catch (e: Exception) {
                            Log.e(TAG, "[setTimer] Error: ${e.message}")
                            result.success(mapOf("success" to false, "message" to "Failed to set timer: ${e.message}"))
                        }
                    }
                    "manageCalendar" -> {
                        val action = call.argument<String>("action")?.lowercase() ?: "open"
                        val title = call.argument<String>("title") ?: "Event"
                        val startTime = (call.argument<Number>("startTimeEpochMs"))?.toLong() ?: System.currentTimeMillis()
                        val endTime = (call.argument<Number>("endTimeEpochMs"))?.toLong() ?: (startTime + 3600000L)
                        try {
                            when (action) {
                                "create", "add" -> {
                                    val insertIntent = Intent(Intent.ACTION_INSERT).apply {
                                        data = CalendarContract.Events.CONTENT_URI
                                        putExtra(CalendarContract.Events.TITLE, title)
                                        putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, startTime)
                                        putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endTime)
                                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                    }
                                    startActivity(insertIntent)
                                    result.success(mapOf("success" to true, "action" to "create", "message" to "Opened calendar to add event: $title"))
                                }
                                "query", "list" -> {
                                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
                                        result.success(mapOf(
                                            "success" to false,
                                            "permissionRequired" to "READ_CALENDAR",
                                            "message" to "Calendar read permission is required to view upcoming events."
                                        ))
                                    } else {
                                        Thread {
                                            try {
                                                val eventsList = mutableListOf<Map<String, Any>>()
                                                val now = System.currentTimeMillis()
                                                val tomorrowEnd = now + 86400000L * 2
                                                val cursor = contentResolver.query(
                                                    CalendarContract.Events.CONTENT_URI,
                                                    arrayOf(
                                                        CalendarContract.Events.TITLE,
                                                        CalendarContract.Events.DTSTART,
                                                        CalendarContract.Events.DTEND,
                                                        CalendarContract.Events.EVENT_LOCATION
                                                    ),
                                                    "${CalendarContract.Events.DTSTART} >= ? AND ${CalendarContract.Events.DTSTART} <= ?",
                                                    arrayOf(now.toString(), tomorrowEnd.toString()),
                                                    "${CalendarContract.Events.DTSTART} ASC"
                                                )
                                                cursor?.use {
                                                    val titleIdx = it.getColumnIndex(CalendarContract.Events.TITLE)
                                                    val startIdx = it.getColumnIndex(CalendarContract.Events.DTSTART)
                                                    val endIdx = it.getColumnIndex(CalendarContract.Events.DTEND)
                                                    val locIdx = it.getColumnIndex(CalendarContract.Events.EVENT_LOCATION)
                                                    var count = 0
                                                    while (it.moveToNext() && count < 10) {
                                                        val evtTitle = if (titleIdx >= 0) it.getString(titleIdx) ?: "" else ""
                                                        val evtStart = if (startIdx >= 0) it.getLong(startIdx) else 0L
                                                        val evtEnd = if (endIdx >= 0) it.getLong(endIdx) else 0L
                                                        val evtLoc = if (locIdx >= 0) it.getString(locIdx) ?: "" else ""
                                                        eventsList.add(mapOf(
                                                            "title" to evtTitle,
                                                            "startTimeEpochMs" to evtStart,
                                                            "endTimeEpochMs" to evtEnd,
                                                            "location" to evtLoc
                                                        ))
                                                        count++
                                                    }
                                                }
                                                val payload = mapOf(
                                                    "success" to true,
                                                    "action" to "query",
                                                    "events" to eventsList,
                                                    "count" to eventsList.size,
                                                    "message" to if (eventsList.isEmpty()) "No upcoming calendar events found." else "Found ${eventsList.size} upcoming events."
                                                )
                                                Handler(Looper.getMainLooper()).post { result.success(payload) }
                                            } catch (e: Exception) {
                                                val errPayload = mapOf(
                                                    "success" to false,
                                                    "message" to "Failed to query calendar: ${e.message}"
                                                )
                                                Handler(Looper.getMainLooper()).post { result.success(errPayload) }
                                            }
                                        }.start()
                                    }
                                }
                                else -> {
                                    val calIntent = Intent(Intent.ACTION_VIEW).apply {
                                        data = Uri.parse("content://com.android.calendar/time/")
                                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                    }
                                    startActivity(calIntent)
                                    result.success(mapOf("success" to true, "action" to "open", "message" to "Opened Calendar"))
                                }
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "[manageCalendar] Error: ${e.message}")
                            result.success(mapOf("success" to false, "message" to "Calendar operation failed: ${e.message}"))
                        }
                    }
                    "getDeviceStatus" -> {
                        try {
                            val batteryFilter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
                            val batteryIntent = registerReceiver(null, batteryFilter)
                            val level = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
                            val scale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
                            val batteryPct = if (level >= 0 && scale > 0) (level * 100) / scale else -1
                            val status = batteryIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
                            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL

                            val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                            val isWifiEnabled = wifiManager?.isWifiEnabled ?: false

                            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                            val currentVol = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
                            val volPct = if (maxVol > 0) (currentVol * 100) / maxVol else 0

                            val msgParts = mutableListOf<String>()
                            if (batteryPct >= 0) {
                                msgParts.add("Battery is at $batteryPct%${if (isCharging) " (charging)" else ""}")
                            }
                            msgParts.add("Wi-Fi is ${if (isWifiEnabled) "enabled" else "disabled"}")
                            msgParts.add("Media volume is $volPct%")
                            if (isFlashlightOn) {
                                msgParts.add("Flashlight is on")
                            }

                            result.success(mapOf(
                                "success" to true,
                                "batteryPercent" to batteryPct,
                                "isCharging" to isCharging,
                                "wifiEnabled" to isWifiEnabled,
                                "musicVolumePercent" to volPct,
                                "flashlightOn" to isFlashlightOn,
                                "message" to msgParts.joinToString(", ") + "."
                            ))
                        } catch (e: Exception) {
                            Log.e(TAG, "[getDeviceStatus] Error: ${e.message}")
                            result.success(mapOf("success" to false, "message" to "Failed to read device status: ${e.message}"))
                        }
                    }
                    "scheduleReminder" -> {
                        val id = call.argument<String>("id") ?: ""
                        val title = call.argument<String>("title") ?: "Reminder"
                        val dueTimeEpochMs = (call.argument<Number>("dueTimeEpochMs"))?.toLong() ?: 0L
                        if (id.isEmpty() || dueTimeEpochMs <= 0L) {
                            result.success(mapOf("success" to false, "message" to "Invalid reminder ID or due time."))
                        } else {
                            val scheduled = ReminderScheduler.scheduleReminder(applicationContext, id, title, dueTimeEpochMs)
                            result.success(mapOf(
                                "success" to scheduled,
                                "id" to id,
                                "scheduledTime" to dueTimeEpochMs,
                                "message" to if (scheduled) "Reminder scheduled successfully" else "Failed to schedule reminder alarm"
                            ))
                        }
                    }
                    "cancelReminder" -> {
                        val id = call.argument<String>("id") ?: ""
                        val cancelled = if (id.isNotEmpty()) ReminderScheduler.cancelReminder(applicationContext, id) else true
                        result.success(mapOf(
                            "success" to cancelled,
                            "id" to id,
                            "message" to "Reminder alarm cancelled"
                        ))
                    }
                    "getLaunchReminderId" -> {
                        val id = launchReminderId
                        launchReminderId = null
                        result.success(id)
                    }
                    "isAccessibilityEnabled" -> {
                        result.success(SiriBotAccessibilityService.isEnabled(applicationContext))
                    }
                    "consumeAccessibilityPausedForPayment" -> {
                        result.success(
                            SiriBotAccessibilityService.consumePausedForPaymentFlag(applicationContext)
                        )
                    }
                    "openAccessibilitySettings" -> {
                        SiriBotAccessibilityService.openSettings(applicationContext)
                        result.success(mapOf("success" to true, "message" to "Opened Accessibility settings."))
                    }
                    "readScreen" -> {
                        val svc = SiriBotAccessibilityService.instance
                        if (svc == null) {
                            result.success(mapOf(
                                "success" to false,
                                "needs_permission" to true,
                                "error" to "SiriBot Screen Assistant accessibility service is not enabled. Please enable it in Android Accessibility settings."
                            ))
                        } else {
                            result.success(svc.readScreen())
                        }
                    }
                    "tapScreenItem" -> {
                        val svc = SiriBotAccessibilityService.instance
                        if (svc == null) {
                            result.success(mapOf(
                                "success" to false,
                                "needs_permission" to true,
                                "error" to "SiriBot Screen Assistant accessibility service is not enabled. Please enable it in Android Accessibility settings."
                            ))
                        } else {
                            val index = (call.argument<Number>("index"))?.toInt()
                            val query = call.argument<String>("query")
                            val x = (call.argument<Number>("x"))?.toInt()
                            val y = (call.argument<Number>("y"))?.toInt()
                            svc.tapItem(index, query, x, y) { resMap ->
                                result.success(resMap)
                            }
                        }
                    }
                    "scrollScreen" -> {
                        val svc = SiriBotAccessibilityService.instance
                        if (svc == null) {
                            result.success(mapOf(
                                "success" to false,
                                "needs_permission" to true,
                                "error" to "SiriBot Screen Assistant accessibility service is not enabled. Please enable it in Android Accessibility settings."
                            ))
                        } else {
                            val direction = call.argument<String>("direction") ?: "down"
                            svc.scrollScreen(direction) { resMap ->
                                result.success(resMap)
                            }
                        }
                    }
                    else -> {
                        result.notImplemented()
                    }
                }
            }

        // Setup MethodChannel for Floating Voice Orb Overlay
        FloatingOverlayManager.init(applicationContext)
        val overlayChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, OVERLAY_CHANNEL)
        FloatingOverlayManager.setCallbacks(
            onTap = {
                Handler(Looper.getMainLooper()).post {
                    overlayChannel.invokeMethod("onOverlayTap", null)
                }
            },
            onCancel = {
                Handler(Looper.getMainLooper()).post {
                    overlayChannel.invokeMethod("onOverlayCancel", null)
                }
            }
        )

        overlayChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "showOverlay" -> {
                    val canDraw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        Settings.canDrawOverlays(applicationContext)
                    } else {
                        true
                    }
                    if (!canDraw) {
                        result.success(false)
                    } else {
                        FloatingOverlayManager.showOverlay()
                        result.success(true)
                    }
                }
                "updateOverlay" -> {
                    val transcript = call.argument<String>("transcript")
                    val isFinal = call.argument<Boolean>("isFinal") ?: false
                    val energy = call.argument<Double>("energy") ?: 0.0
                    val status = call.argument<String>("status")
                    FloatingOverlayManager.updateOverlay(transcript, isFinal, energy, status)
                    result.success(true)
                }
                "hideOverlay" -> {
                    FloatingOverlayManager.hideOverlay()
                    result.success(true)
                }
                "isOverlayVisible" -> {
                    result.success(FloatingOverlayManager.isOverlayVisible())
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        // Setup MethodChannel for Android Keystore-encrypted OAuth Token Vault
        val secureVaultChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_VAULT_CHANNEL)
        secureVaultChannel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "saveSecureToken" -> {
                        val key = call.argument<String>("key")
                        val value = call.argument<String>("value")
                        if (key.isNullOrEmpty() || value == null) {
                            result.error("INVALID_ARGS", "Key and value are required", null)
                        } else {
                            val encrypted = encryptWithKeystore(value)
                            getSharedPreferences(VAULT_PREFS, Context.MODE_PRIVATE)
                                .edit()
                                .putString(key, encrypted)
                                .apply()
                            result.success(true)
                        }
                    }
                    "getSecureToken" -> {
                        val key = call.argument<String>("key")
                        if (key.isNullOrEmpty()) {
                            result.success(null)
                        } else {
                            val encrypted = getSharedPreferences(VAULT_PREFS, Context.MODE_PRIVATE)
                                .getString(key, null)
                            if (encrypted.isNullOrEmpty()) {
                                result.success(null)
                            } else {
                                val decrypted = decryptWithKeystore(encrypted)
                                result.success(decrypted)
                            }
                        }
                    }
                    "deleteSecureToken" -> {
                        val key = call.argument<String>("key")
                        if (!key.isNullOrEmpty()) {
                            getSharedPreferences(VAULT_PREFS, Context.MODE_PRIVATE)
                                .edit()
                                .remove(key)
                                .apply()
                        }
                        result.success(true)
                    }
                    "clearSecureTokens" -> {
                        getSharedPreferences(VAULT_PREFS, Context.MODE_PRIVATE)
                            .edit()
                            .clear()
                            .apply()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.e(TAG, "[SecureVault] Error handling ${call.method}: ${e.message}")
                result.error("VAULT_ERROR", e.message, null)
            }
        }
    }

    private fun getOrCreateVaultSecretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existingKey = keyStore.getKey(VAULT_KEY_ALIAS, null) as? SecretKey
        if (existingKey != null) return existingKey

        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            VAULT_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun encryptWithKeystore(plaintext: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateVaultSecretKey())
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(1 + iv.size + ciphertext.size)
        combined[0] = iv.size.toByte()
        System.arraycopy(iv, 0, combined, 1, iv.size)
        System.arraycopy(ciphertext, 0, combined, 1 + iv.size, ciphertext.size)
        return Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun decryptWithKeystore(encoded: String): String? {
        return try {
            val combined = Base64.decode(encoded, Base64.NO_WRAP)
            if (combined.size < 2) return null
            val ivLen = combined[0].toInt() and 0xFF
            if (combined.size <= 1 + ivLen) return null
            val iv = combined.copyOfRange(1, 1 + ivLen)
            val ciphertext = combined.copyOfRange(1 + ivLen, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateVaultSecretKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ciphertext), Charsets.UTF_8)
        } catch (e: Exception) {
            Log.e(TAG, "[SecureVault] Decryption failed: ${e.message}")
            null
        }
    }

    private fun getAppDisplayName(appName: String): String {
        return when (appName.lowercase()) {
            "youtube" -> "YouTube"
            "chrome" -> "Chrome"
            "settings" -> "Settings"
            "whatsapp" -> "WhatsApp"
            "gmail" -> "Gmail"
            "redbus" -> "redBus"
            "spotify" -> "Spotify"
            else -> appName.replaceFirstChar { if (it.isLowerCase()) it.titlecase(Locale.ROOT) else it.toString() }
        }
    }

    private fun resolveAndLaunchApp(appNameRaw: String, explicitPackage: String?, stayInForeground: Boolean = false): Map<String, Any> {
        val appName = appNameRaw.trim().lowercase()
        Log.i(TAG, "[openApp] resolveAndLaunchApp: appName=\"$appName\", explicitPackage=$explicitPackage, stayInForeground=$stayInForeground")

        val isDebugBuild = (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (stayInForeground && isDebugBuild) {
            val candidatePackages = mutableListOf<String>()
            if (!explicitPackage.isNullOrEmpty()) {
                candidatePackages.add(explicitPackage)
            }
            when (appName) {
                "youtube" -> {
                    candidatePackages.add("com.google.android.youtube")
                    candidatePackages.add("com.google.android.apps.youtube.mango")
                }
                "chrome", "google chrome" -> {
                    candidatePackages.add("com.android.chrome")
                }
                "gmail", "email" -> {
                    candidatePackages.add("com.google.android.gm")
                }
                "settings", "setting" -> {
                    candidatePackages.add("com.android.settings")
                }
            }
            for (pkg in candidatePackages) {
                val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
                if (launchIntent != null) {
                    Log.i(TAG, "[openApp] [TEST_MODE] Successfully verified launch intent for $pkg ($appName)")
                    return mapOf(
                        "success" to true,
                        "message" to "Opened ${getAppDisplayName(appName)}",
                        "packageName" to pkg
                    )
                }
            }
        }

        // 1. Direct system actions: Settings, Camera
        if (appName == "settings" || appName == "setting") {
            return try {
                val intent = Intent(Settings.ACTION_SETTINGS).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                }
                startActivity(intent)
                mapOf("success" to true, "message" to "Opened Settings", "packageName" to "com.android.settings")
            } catch (e: Exception) {
                Log.e(TAG, "[openApp] Failed to open Settings: $e")
                mapOf("success" to false, "message" to "Failed to open Settings: ${e.message}")
            }
        }

        if (appName == "camera") {
            return try {
                val intent = Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                }
                startActivity(intent)
                mapOf("success" to true, "message" to "Opened Camera", "packageName" to "camera")
            } catch (e: Exception) {
                Log.e(TAG, "[openApp] Failed to open Camera: $e")
                mapOf("success" to false, "message" to "Failed to open Camera: ${e.message}")
            }
        }

        // 2. Candidate packages for known common apps & variants
        val candidatePackages = mutableListOf<String>()
        if (!explicitPackage.isNullOrEmpty()) {
            candidatePackages.add(explicitPackage)
        }

        when (appName) {
            "youtube" -> {
                candidatePackages.add("com.google.android.youtube")
                candidatePackages.add("com.google.android.apps.youtube.mango") // YouTube Go
                candidatePackages.add("com.google.android.youtube.tv")
            }
            "chrome", "google chrome" -> {
                candidatePackages.add("com.android.chrome")
                candidatePackages.add("com.chrome.beta")
                candidatePackages.add("com.chrome.dev")
                candidatePackages.add("com.chrome.canary")
            }
            "whatsapp" -> {
                candidatePackages.add("com.whatsapp")
                candidatePackages.add("com.whatsapp.w4b") // WhatsApp Business
            }
            "gmail", "email" -> {
                candidatePackages.add("com.google.android.gm")
            }
            "maps", "google maps" -> {
                candidatePackages.add("com.google.android.apps.maps")
            }
            "spotify" -> {
                candidatePackages.add("com.spotify.music")
                candidatePackages.add("com.spotify.lite")
            }
            "redbus" -> {
                candidatePackages.add("in.redbus.android")
            }
            "albums", "photos", "gallery" -> {
                candidatePackages.add("com.google.android.apps.photos")
                candidatePackages.add("com.vivo.gallery") // Vivo standard gallery
                candidatePackages.add("com.android.gallery3d")
            }
        }

        // Check explicit and mapped candidate packages
        for (pkg in candidatePackages) {
            val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
            if (launchIntent != null) {
                ensureBackgroundServiceRunning()
                launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(launchIntent)
                Log.i(TAG, "[openApp] Successfully launched candidate package $pkg for $appName")
                return mapOf(
                    "success" to true,
                    "message" to "Opened ${getAppDisplayName(appName)}",
                    "packageName" to pkg
                )
            }
        }

        // 3. Dynamic lookup across all installed launcher applications
        try {
            val mainIntent = Intent(Intent.ACTION_MAIN, null).apply {
                addCategory(Intent.CATEGORY_LAUNCHER)
            }
            val resolveInfos = packageManager.queryIntentActivities(mainIntent, 0)
            for (info in resolveInfos) {
                val pkg = info.activityInfo.packageName
                val label = info.loadLabel(packageManager).toString().lowercase()
                if (label == appName || label.contains(appName) || pkg.lowercase().contains(appName)) {
                    val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
                    if (launchIntent != null) {
                        ensureBackgroundServiceRunning()
                        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(launchIntent)
                        Log.i(TAG, "[openApp] Dynamically resolved and launched $pkg ($label) for $appName")
                        return mapOf(
                            "success" to true,
                            "message" to "Opened ${info.loadLabel(packageManager)}",
                            "packageName" to pkg
                        )
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "[openApp] Dynamic package query exception: $e")
        }

        // 4. Fallback for Chrome: generic browser intent
        if (appName == "chrome") {
            try {
                val browserIntent = Intent(Intent.ACTION_VIEW, Uri.parse("https://www.google.com")).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (browserIntent.resolveActivity(packageManager) != null) {
                    ensureBackgroundServiceRunning()
                    startActivity(browserIntent)
                    return mapOf("success" to true, "message" to "Opened Chrome", "packageName" to "browser")
                }
            } catch (_: Exception) {}
        }

        Log.w(TAG, "[openApp] Application not found: $appName")
        return mapOf(
            "success" to false,
            "message" to "Application not found: $appName"
        )
    }

    /**
     * Ensures SiriBotBackgroundService is running with its foreground microphone service
     * before launching an external application so background capture is not muted on Android 11+.
     * Does NOT duplicate or restart the service if it is already running.
     */
    private fun ensureBackgroundServiceRunning() {
        if (!SiriBotBackgroundService.isRunning) {
            Log.i(TAG, "[ensureBackgroundServiceRunning] SiriBotBackgroundService is not running; starting foreground service")
            val serviceIntent = Intent(this, SiriBotBackgroundService::class.java).apply {
                action = SiriBotBackgroundService.ACTION_START
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(serviceIntent)
            } else {
                startService(serviceIntent)
            }
        } else {
            Log.d(TAG, "[ensureBackgroundServiceRunning] SiriBotBackgroundService is already running; preserving existing instance")
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            PERMISSION_REQUEST_CODE -> {
                val granted = grantResults.isNotEmpty() &&
                        grantResults[0] == PackageManager.PERMISSION_GRANTED
                val requestedPerm = pendingRequestedPermission ?: Manifest.permission.RECORD_AUDIO
                val statusStr = if (granted) {
                    "granted"
                } else if (!ActivityCompat.shouldShowRequestPermissionRationale(this, requestedPerm)) {
                    "permanentlyDenied"
                } else {
                    "denied"
                }
                Log.i(TAG, "[Permission] $requestedPerm result: $statusStr")
                pendingPermissionResult?.success(statusStr)
                pendingPermissionResult = null
                pendingRequestedPermission = null
            }
            NOTIFICATION_PERMISSION_REQUEST_CODE -> {
                val granted = grantResults.isNotEmpty() &&
                        grantResults[0] == PackageManager.PERMISSION_GRANTED
                Log.i(TAG, "[Permission] Notification permission result: granted=$granted")
                pendingNotificationResult?.success(if (granted) "granted" else "denied")
                pendingNotificationResult = null
            }
        }
    }

    private fun normalizeContactName(raw: String): String {
        val sb = StringBuilder()
        val cleaned = raw.lowercase()
            .replace("sh", "s")
            .replace("ph", "f")
            .replace("th", "t")
            .replace("dh", "d")
            .replace("bh", "b")
            .replace("kh", "k")
            .replace("gh", "g")
            .replace("ee", "i")
            .replace("oo", "u")
        for (ch in cleaned) {
            if (ch.isLetterOrDigit()) {
                if (sb.isEmpty() || sb.last() != ch) {
                    sb.append(ch)
                }
            } else if (ch.isWhitespace() && sb.isNotEmpty() && sb.last() != ' ') {
                sb.append(' ')
            }
        }
        return sb.toString().trim()
    }

    private fun bestContactDistance(query: String, fullName: String): Int {
        if (query.isEmpty() || fullName.isEmpty()) return Int.MAX_VALUE
        var best = levenshteinDistance(query, fullName.replace(" ", ""))
        for (word in fullName.split(' ')) {
            if (word.isNotEmpty()) {
                val d = levenshteinDistance(query, word)
                if (d < best) best = d
            }
        }
        return best
    }

    private fun levenshteinDistance(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        val prev = IntArray(b.length + 1) { it }
        val curr = IntArray(b.length + 1)
        for (i in 1..a.length) {
            curr[0] = i
            for (j in 1..b.length) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                curr[j] = minOf(curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost)
            }
            for (j in 0..b.length) prev[j] = curr[j]
        }
        return prev[b.length]
    }

    private fun mapToolPermission(permissionKey: String): String? {
        return when (permissionKey.trim().uppercase()) {
            "RECORD_AUDIO" -> Manifest.permission.RECORD_AUDIO
            "READ_CONTACTS" -> Manifest.permission.READ_CONTACTS
            "CALL_PHONE" -> Manifest.permission.CALL_PHONE
            "READ_CALENDAR" -> Manifest.permission.READ_CALENDAR
            "WRITE_CALENDAR" -> Manifest.permission.WRITE_CALENDAR
            "POST_NOTIFICATIONS" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Manifest.permission.POST_NOTIFICATIONS
            } else {
                null
            }
            else -> null
        }
    }

    override fun onDestroy() {
        Log.i(TAG, "[MainActivity] onDestroy called (serviceRunning=${SiriBotBackgroundService.isRunning})")
        if (activeActivityRef?.get() === this) {
            activeActivityRef = null
        }
        pendingPermissionResult = null
        pendingNotificationResult = null
        if (!SiriBotBackgroundService.isRunning) {
            Log.i(TAG, "[MainActivity] Background service is NOT running. Stopping native audio recording and TTS.")
            NativeAudioRecordManager.stopRecording()
            NativeAudioTrackPlayer.release()
            FloatingOverlayManager.hideOverlay()
            FlutterEngineCache.getInstance().remove(ENGINE_CACHE_ID)
            bgMethodChannel = null
            ttsMethodChannel = null
            try {
                textToSpeech?.stop()
                textToSpeech?.shutdown()
                textToSpeech = null
            } catch (_: Exception) {}
        } else {
            Log.i(TAG, "[MainActivity] Background service IS running. Preserving native audio recording and TTS.")
        }
        super.onDestroy()
    }
}
