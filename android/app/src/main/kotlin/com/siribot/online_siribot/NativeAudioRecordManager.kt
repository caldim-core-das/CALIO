package com.siribot.online_siribot

import android.Manifest
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.EventChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Singleton managing hardware AudioRecord capture, background worker thread,
 * and dispatching 3200-byte (100ms) 16kHz PCM chunks to Flutter EventChannel.
 *
 * Decoupled from Activity lifecycle to allow uninterrupted background recording.
 */
object NativeAudioRecordManager {
    private const val TAG = "SiriBotAudio"
    private const val MAX_DEBUG_CAPTURE_CHUNKS = 300 // ~30 seconds (~960 KB) in debuggable builds only

    @Volatile
    private var audioRecord: AudioRecord? = null
    @Volatile
    private var noiseSuppressor: NoiseSuppressor? = null
    @Volatile
    private var echoCanceler: AcousticEchoCanceler? = null
    @Volatile
    private var recordingThread: Thread? = null
    private val isRecording = AtomicBoolean(false)
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    fun setEventSink(sink: EventChannel.EventSink?) {
        Log.i(TAG, "[NativeAudioRecordManager] setEventSink: ${if (sink != null) "registered" else "cleared"}")
        eventSink = sink
    }

    fun isRecordingActive(): Boolean = isRecording.get()

    @Synchronized
    fun startRecording(
        context: Context,
        sampleRate: Int,
        chunkSizeBytes: Int,
        requestedSource: String,
        onSuccess: () -> Unit,
        onError: (errorCode: String, errorMessage: String) -> Unit
    ) {
        if (isRecording.get()) {
            Log.w(TAG, "[NativeAudioRecordManager] startRecording called while already recording; ignoring")
            onSuccess()
            return
        }

        val hasPerm = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasPerm) {
            Log.e(TAG, "[NativeAudioRecordManager] ERROR: RECORD_AUDIO permission not granted")
            onError("PERMISSION_DENIED", "RECORD_AUDIO permission not granted")
            return
        }

        val channelConfig = AudioFormat.CHANNEL_IN_MONO
        val audioFormat = AudioFormat.ENCODING_PCM_16BIT
        val minBufferSize = AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat)

        Log.i(
            TAG,
            "[NativeAudioRecordManager] Parameters: sampleRate=$sampleRate Hz, format=PCM_16BIT, channel=MONO, minBufferSize=$minBufferSize bytes, targetChunkSize=$chunkSizeBytes bytes, requestedSource=$requestedSource"
        )

        if (minBufferSize == AudioRecord.ERROR || minBufferSize == AudioRecord.ERROR_BAD_VALUE) {
            Log.e(TAG, "[NativeAudioRecordManager] ERROR: AudioRecord.getMinBufferSize returned error ($minBufferSize)")
            onError("INIT_FAILED", "Invalid AudioRecord parameters: minBufferSize=$minBufferSize")
            return
        }

        val bufferSize = Math.max(minBufferSize, chunkSizeBytes * 2)
        val (initRecord, audioSourceUsed) = createAndInitAudioRecord(
            sampleRate,
            channelConfig,
            audioFormat,
            bufferSize,
            requestedSource
        )

        audioRecord = initRecord
        val initState = audioRecord?.state
        val isInit = initState == AudioRecord.STATE_INITIALIZED

        Log.i(
            TAG,
            "[NativeAudioRecordManager] Initialization result: source=$audioSourceUsed, state=${if (isInit) "STATE_INITIALIZED" else "STATE_UNINITIALIZED ($initState)"}, bufferSize=$bufferSize bytes"
        )

        if (!isInit) {
            audioRecord?.release()
            audioRecord = null
            Log.e(TAG, "[NativeAudioRecordManager] ERROR: AudioRecord failed to initialize with both sources")
            onError("INIT_FAILED", "AudioRecord initialization failed")
            return
        }

        try {
            audioRecord?.startRecording()
            val recState = audioRecord?.recordingState
            val isRecordingActive = recState == AudioRecord.RECORDSTATE_RECORDING
            Log.i(
                TAG,
                "[NativeAudioRecordManager] startRecording() called: recordingState=${if (isRecordingActive) "RECORDSTATE_RECORDING" else "RECORDSTATE_STOPPED ($recState)"}"
            )

            if (!isRecordingActive) {
                audioRecord?.stop()
                audioRecord?.release()
                audioRecord = null
                Log.e(TAG, "[NativeAudioRecordManager] ERROR: AudioRecord failed to enter RECORDSTATE_RECORDING")
                onError("START_FAILED", "AudioRecord failed to start recording")
                return
            }

            // Enable hardware acoustic noise suppressor and echo canceler where supported by device DSP
            audioRecord?.let { record ->
                attachDspEffects(record.audioSessionId)
            }

            val isDebuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
            val appFilesDir = context.filesDir

            isRecording.set(true)

            val readBufferSize = chunkSizeBytes
            recordingThread = Thread({
                val buffer = ByteArray(readBufferSize)
                var chunkCount = 0
                var totalBytes: Long = 0
                var consecutiveZeroChunks = 0
                var currentSource = audioSourceUsed

                val fos = if (isDebuggable) {
                    val captureFile = File(appFilesDir, "live_capture.pcm")
                    try {
                        FileOutputStream(captureFile, false)
                    } catch (e: Exception) {
                        Log.w(TAG, "[NativeAudioRecordManager] Unable to open live_capture.pcm: ${e.message}")
                        null
                    }
                } else {
                    null
                }

                Log.i(TAG, "[AudioRecordingThread] Background read loop started (buffer size: $readBufferSize bytes, source: $currentSource)")

                while (isRecording.get()) {
                    val record = audioRecord ?: break
                    val bytesRead = record.read(buffer, 0, buffer.size)

                    if (bytesRead > 0 && isRecording.get()) {
                        chunkCount++
                        totalBytes += bytesRead

                        if (fos != null && chunkCount <= MAX_DEBUG_CAPTURE_CHUNKS) {
                            try {
                                fos.write(buffer, 0, bytesRead)
                                if (chunkCount % 10 == 0 || chunkCount == MAX_DEBUG_CAPTURE_CHUNKS) {
                                    fos.flush()
                                }
                            } catch (_: Exception) {}
                        }

                        // Diagnostic peak amplitude and RMS calculation
                        val sampleCount = bytesRead / 2
                        var maxPeak = 0
                        var sumSquares = 0.0
                        for (i in 0 until sampleCount) {
                            val low = buffer[i * 2].toInt() and 0xFF
                            val high = buffer[i * 2 + 1].toInt()
                            val sample = ((high shl 8) or low).toShort().toInt()
                            val absVal = Math.abs(sample)
                            if (absVal > maxPeak) maxPeak = absVal
                            sumSquares += (sample.toDouble() * sample.toDouble())
                        }
                        val rms = if (sampleCount > 0) Math.sqrt(sumSquares / sampleCount) else 0.0

                        if (chunkCount <= 5 || chunkCount % 20 == 0 || maxPeak > 1500) {
                            Log.d(
                                TAG,
                                "[AudioRecord] Chunk #$chunkCount: bytesRead=$bytesRead, totalBytes=$totalBytes, Peak=$maxPeak, RMS=${String.format("%.1f", rms)}, nonZero=${maxPeak > 0}, source=$currentSource"
                            )
                        }

                        if (maxPeak == 0) {
                            consecutiveZeroChunks++
                        } else {
                            consecutiveZeroChunks = 0
                        }

                        if (eventSink != null && isRecording.get()) {
                            val chunkCopy = buffer.copyOf(bytesRead)
                            mainHandler.post {
                                if (isRecording.get()) {
                                    eventSink?.success(chunkCopy)
                                }
                            }
                        } else if (chunkCount % 50 == 0) {
                            Log.w(TAG, "[NativeAudioRecordManager] eventSink is null; chunk #$chunkCount skipped")
                        }

                        // Recover if Android/OEM silently mutes the AudioRecord handle (100 consecutive all-zero chunks ~10s)
                        if (consecutiveZeroChunks >= 100 && isRecording.get()) {
                            consecutiveZeroChunks = 0
                            Log.w(TAG, "[NativeAudioRecordManager] Detected 100 consecutive all-zero audio chunks; reinitializing AudioRecord...")
                            releaseDspEffects()
                            try {
                                audioRecord?.stop()
                            } catch (_: Exception) {}
                            try {
                                audioRecord?.release()
                            } catch (_: Exception) {}
                            audioRecord = null
                            val (newRecord, newSource) = createAndInitAudioRecord(
                                sampleRate,
                                channelConfig,
                                audioFormat,
                                bufferSize,
                                requestedSource
                            )
                            if (newRecord != null && newRecord.state == AudioRecord.STATE_INITIALIZED) {
                                try {
                                    newRecord.startRecording()
                                    if (newRecord.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                                        audioRecord = newRecord
                                        attachDspEffects(newRecord.audioSessionId)
                                        currentSource = newSource
                                        Log.i(TAG, "[NativeAudioRecordManager] Reinitialized AudioRecord after zero-stream (source=$currentSource)")
                                    } else {
                                        newRecord.release()
                                    }
                                } catch (e: Exception) {
                                    Log.w(TAG, "[NativeAudioRecordManager] Failed restarting AudioRecord after zero-stream: ${e.message}")
                                    try { newRecord.release() } catch (_: Exception) {}
                                }
                            }
                        }
                    } else if (bytesRead < 0) {
                        val errorName = when (bytesRead) {
                            AudioRecord.ERROR_INVALID_OPERATION -> "ERROR_INVALID_OPERATION"
                            AudioRecord.ERROR_BAD_VALUE -> "ERROR_BAD_VALUE"
                            AudioRecord.ERROR_DEAD_OBJECT -> "ERROR_DEAD_OBJECT"
                            AudioRecord.ERROR -> "ERROR"
                            else -> "UNKNOWN ($bytesRead)"
                        }
                        Log.e(TAG, "[NativeAudioRecordManager] read() returned error: $errorName")

                        // Attempt automatic recovery for audio focus/device transitions during app launches
                        var recovered = false
                        if (isRecording.get()) {
                            Log.w(TAG, "[NativeAudioRecordManager] Attempting AudioRecord recovery after $errorName...")
                            releaseDspEffects()
                            try {
                                audioRecord?.stop()
                            } catch (_: Exception) {}
                            try {
                                audioRecord?.release()
                            } catch (_: Exception) {}
                            audioRecord = null

                            val backoffMs = longArrayOf(200L, 400L, 600L)
                            for ((attemptIndex, delayMs) in backoffMs.withIndex()) {
                                try {
                                    Thread.sleep(delayMs)
                                } catch (_: InterruptedException) {
                                    break
                                }
                                if (!isRecording.get()) break

                                val (newRecord, newSource) = createAndInitAudioRecord(
                                    sampleRate,
                                    channelConfig,
                                    audioFormat,
                                    bufferSize,
                                    requestedSource
                                )
                                if (newRecord != null && newRecord.state == AudioRecord.STATE_INITIALIZED) {
                                    try {
                                        newRecord.startRecording()
                                        if (newRecord.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                                            audioRecord = newRecord
                                            attachDspEffects(newRecord.audioSessionId)
                                            currentSource = newSource
                                            recovered = true
                                            Log.i(TAG, "[NativeAudioRecordManager] AudioRecord recovered on attempt ${attemptIndex + 1} with $newSource")
                                            break
                                        } else {
                                            newRecord.release()
                                        }
                                    } catch (e: Exception) {
                                        try {
                                            newRecord.release()
                                        } catch (_: Exception) {}
                                        Log.e(TAG, "[NativeAudioRecordManager] Recovery attempt ${attemptIndex + 1} failed to start: ${e.message}")
                                    }
                                } else {
                                    try {
                                        newRecord?.release()
                                    } catch (_: Exception) {}
                                }
                            }
                        }

                        if (!recovered) {
                            Log.e(TAG, "[NativeAudioRecordManager] AudioRecord recovery failed. Halting capture loop.")
                            isRecording.set(false)
                            mainHandler.post {
                                eventSink?.error("AUDIO_RECORD_ERROR", "Audio capture failed ($errorName) and could not recover", null)
                            }
                            break
                        }
                    } else if (bytesRead == 0) {
                        try {
                            Thread.sleep(10)
                        } catch (_: InterruptedException) {}
                    }
                }

                try {
                    fos?.flush()
                    fos?.close()
                } catch (_: Exception) {}

                // Always ensure isRecording is false if thread exits
                isRecording.set(false)

                Log.i(
                    TAG,
                    "[AudioRecordingThread] Read loop completed. Total chunks: $chunkCount, Total bytes: $totalBytes"
                )
            }, "AudioRecordingThread")
            recordingThread?.start()

            onSuccess()
        } catch (e: Exception) {
            Log.e(TAG, "[NativeAudioRecordManager] Exception in startRecording: ${e.message}", e)
            isRecording.set(false)
            releaseDspEffects()
            try {
                audioRecord?.stop()
            } catch (_: Exception) {}
            try {
                audioRecord?.release()
            } catch (_: Exception) {}
            audioRecord = null
            onError("START_FAILED", "Exception starting audio capture: ${e.message}")
        }
    }

    private fun attachDspEffects(sessionId: Int) {
        releaseDspEffects()
        try {
            if (NoiseSuppressor.isAvailable()) {
                noiseSuppressor = NoiseSuppressor.create(sessionId)?.apply {
                    enabled = true
                }
                Log.i(TAG, "[NativeAudioRecordManager] Hardware NoiseSuppressor enabled on session $sessionId")
            } else {
                Log.i(TAG, "[NativeAudioRecordManager] NoiseSuppressor not available on this device")
            }
        } catch (e: Exception) {
            Log.w(TAG, "[NativeAudioRecordManager] Could not enable NoiseSuppressor: ${e.message}")
        }

        try {
            if (AcousticEchoCanceler.isAvailable()) {
                echoCanceler = AcousticEchoCanceler.create(sessionId)?.apply {
                    enabled = true
                }
                Log.i(TAG, "[NativeAudioRecordManager] Hardware AcousticEchoCanceler enabled on session $sessionId")
            } else {
                Log.i(TAG, "[NativeAudioRecordManager] AcousticEchoCanceler not available on this device")
            }
        } catch (e: Exception) {
            Log.w(TAG, "[NativeAudioRecordManager] Could not enable AcousticEchoCanceler: ${e.message}")
        }
        Log.i(
            TAG,
            "[NativeAudioRecordManager] Active DSP summary for session $sessionId: NoiseSuppressor=${noiseSuppressor?.enabled == true}, AcousticEchoCanceler=${echoCanceler?.enabled == true}"
        )
    }

    private fun releaseDspEffects() {
        try {
            noiseSuppressor?.release()
            noiseSuppressor = null
        } catch (e: Exception) {
            Log.w(TAG, "[NativeAudioRecordManager] Error releasing NoiseSuppressor: ${e.message}")
        }
        try {
            echoCanceler?.release()
            echoCanceler = null
        } catch (e: Exception) {
            Log.w(TAG, "[NativeAudioRecordManager] Error releasing AcousticEchoCanceler: ${e.message}")
        }
    }

    private fun createAndInitAudioRecord(
        sampleRate: Int,
        channelConfig: Int,
        audioFormat: Int,
        bufferSize: Int,
        requestedSource: String
    ): Pair<AudioRecord?, String> {
        val isVoiceRec = requestedSource.equals("VOICE_RECOGNITION", ignoreCase = true)
        var sourceInt = if (isVoiceRec) MediaRecorder.AudioSource.VOICE_RECOGNITION else MediaRecorder.AudioSource.MIC
        var audioSourceUsed = if (isVoiceRec) "VOICE_RECOGNITION" else "MIC"

        var record: AudioRecord? = null
        try {
            record = AudioRecord(
                sourceInt,
                sampleRate,
                channelConfig,
                audioFormat,
                bufferSize
            )

            if (record.state != AudioRecord.STATE_INITIALIZED) {
                val fallbackSource = if (isVoiceRec) MediaRecorder.AudioSource.MIC else MediaRecorder.AudioSource.VOICE_RECOGNITION
                val fallbackName = if (isVoiceRec) "MIC" else "VOICE_RECOGNITION"
                Log.w(TAG, "[NativeAudioRecordManager] $audioSourceUsed failed to initialize. Falling back to $fallbackName...")
                record.release()
                sourceInt = fallbackSource
                audioSourceUsed = fallbackName
                record = AudioRecord(
                    sourceInt,
                    sampleRate,
                    channelConfig,
                    audioFormat,
                    bufferSize
                )
            }
        } catch (e: Exception) {
            Log.e(TAG, "[NativeAudioRecordManager] Exception in createAndInitAudioRecord: ${e.message}")
        }
        return Pair(record, audioSourceUsed)
    }

    @Synchronized
    fun stopRecording() {
        Log.i(TAG, "[NativeAudioRecordManager] Stopping audio recording...")
        isRecording.set(false)

        try {
            audioRecord?.stop()
            Log.d(TAG, "[NativeAudioRecordManager] AudioRecord.stop() completed")
        } catch (e: Exception) {
            Log.e(TAG, "[NativeAudioRecordManager] Error stopping AudioRecord: ${e.message}")
        }

        try {
            recordingThread?.interrupt()
            recordingThread?.join(500)
            recordingThread = null
            Log.d(TAG, "[NativeAudioRecordManager] Recording thread joined and terminated")
        } catch (e: Exception) {
            Log.e(TAG, "[NativeAudioRecordManager] Error terminating recording thread: ${e.message}")
        }

        releaseDspEffects()
        mainHandler.removeCallbacksAndMessages(null)

        try {
            audioRecord?.release()
            audioRecord = null
            Log.i(TAG, "[NativeAudioRecordManager] AudioRecord released successfully")
        } catch (e: Exception) {
            Log.e(TAG, "[NativeAudioRecordManager] Error releasing AudioRecord: ${e.message}")
        }
    }
}
