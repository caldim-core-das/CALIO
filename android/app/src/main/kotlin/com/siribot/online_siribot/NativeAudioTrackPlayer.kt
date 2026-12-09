package com.siribot.online_siribot

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.util.Log
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Minimal 24 kHz, 16-bit mono PCM AudioTrack player for Gemini Live audio output.
 * Supports immediate pause+flush on user interruption (barge-in) without blocking the UI thread.
 */
object NativeAudioTrackPlayer {
    private const val TAG = "SiriBotLiveAudio"
    private const val SAMPLE_RATE = 24000

    @Volatile
    private var audioTrack: AudioTrack? = null
    @Volatile
    private var isReleased = false
    @Volatile
    var onPlaybackError: ((String) -> Unit)? = null
    private val isPlaying = AtomicBoolean(false)
    private val generation = AtomicLong(0L)
    @Volatile
    private var writeExecutor: ExecutorService? = Executors.newSingleThreadExecutor()
    private val trackLock = Any()

    private fun ensureWriteExecutor(): ExecutorService {
        val current = writeExecutor
        if (current != null && !current.isShutdown && !current.isTerminated) {
            return current
        }
        return Executors.newSingleThreadExecutor().also { writeExecutor = it }
    }

    fun start(): Boolean {
        synchronized(trackLock) {
            isReleased = false
            ensureWriteExecutor()
            val existing = audioTrack
            if (existing != null && existing.state == AudioTrack.STATE_INITIALIZED) {
                try {
                    if (existing.playState != AudioTrack.PLAYSTATE_PLAYING) {
                        existing.flush()
                        existing.play()
                    }
                    generation.incrementAndGet()
                    isPlaying.set(true)
                    return true
                } catch (e: Exception) {
                    Log.w(TAG, "[NativeAudioTrackPlayer] Reuse failed, recreating AudioTrack: ${e.message}")
                }
            }

            releaseLocked()

            val minBuffer = AudioTrack.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuffer <= 0) {
                Log.e(TAG, "[NativeAudioTrackPlayer] Invalid minBufferSize: $minBuffer")
                return false
            }

            val bufferSize = maxOf(minBuffer, 24000 * 2 / 5) // >= 200ms buffer
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANT)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val format = AudioFormat.Builder()
                .setSampleRate(SAMPLE_RATE)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build()

            val track = AudioTrack(
                attrs,
                format,
                bufferSize,
                AudioTrack.MODE_STREAM,
                AudioManager.AUDIO_SESSION_ID_GENERATE
            )

            if (track.state != AudioTrack.STATE_INITIALIZED) {
                Log.e(TAG, "[NativeAudioTrackPlayer] AudioTrack failed to initialize")
                track.release()
                return false
            }

            track.play()
            audioTrack = track
            generation.incrementAndGet()
            isPlaying.set(true)
            Log.i(TAG, "[NativeAudioTrackPlayer] Started 24kHz PCM playback (bufferSize=$bufferSize)")
            return true
        }
    }

    fun writePcm(pcmBytes: ByteArray): Boolean {
        if (pcmBytes.isEmpty()) return false
        if (isReleased || !isPlaying.get()) {
            Log.d(TAG, "[NativeAudioTrackPlayer] Rejecting writePcm (isReleased=$isReleased, isPlaying=${isPlaying.get()})")
            return false
        }
        val copy = pcmBytes.copyOf()
        val taskGen = generation.get()
        val executor = synchronized(trackLock) {
            if (isReleased) return false
            ensureWriteExecutor()
        }
        try {
            executor.execute {
            if (isReleased || !isPlaying.get() || taskGen != generation.get()) return@execute
            val track = audioTrack ?: return@execute
            if (track.state != AudioTrack.STATE_INITIALIZED) return@execute
            try {
                var offset = 0
                while (offset < copy.size && !isReleased && isPlaying.get() && taskGen == generation.get()) {
                    val written = track.write(copy, offset, copy.size - offset, AudioTrack.WRITE_NON_BLOCKING)
                    if (written < 0) {
                        val msg = "AudioTrack write error code=$written"
                        Log.w(TAG, "[NativeAudioTrackPlayer] $msg")
                        isPlaying.set(false)
                        onPlaybackError?.invoke(msg)
                        break
                    }
                    if (written == 0) {
                        try {
                            Thread.sleep(5)
                        } catch (_: InterruptedException) {
                            break
                        }
                    } else {
                        offset += written
                    }
                }
            } catch (e: Exception) {
                val msg = "AudioTrack write exception: ${e.message}"
                Log.w(TAG, "[NativeAudioTrackPlayer] $msg")
                onPlaybackError?.invoke(msg)
            }
            }
        } catch (e: Exception) {
            Log.w(TAG, "[NativeAudioTrackPlayer] Executor rejected writePcm: ${e.message}")
            return false
        }
        return true
    }

    fun stopAndFlush() {
        isPlaying.set(false)
        generation.incrementAndGet()
        synchronized(trackLock) {
            val track = audioTrack ?: return
            try {
                if (track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    track.pause()
                }
                track.flush()
                Log.i(TAG, "[NativeAudioTrackPlayer] Flushed and paused playback")
            } catch (e: Exception) {
                Log.w(TAG, "[NativeAudioTrackPlayer] stopAndFlush warning: ${e.message}")
            }
        }
    }

    fun release() {
        isPlaying.set(false)
        isReleased = true
        generation.incrementAndGet()
        synchronized(trackLock) {
            releaseLocked()
            try {
                writeExecutor?.shutdownNow()
            } catch (_: Exception) {}
            writeExecutor = null
        }
    }

    private fun releaseLocked() {
        val track = audioTrack ?: return
        audioTrack = null
        try {
            if (track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                track.pause()
            }
            track.flush()
            track.stop()
        } catch (_: Exception) {}
        try {
            track.release()
        } catch (_: Exception) {}
    }
}
