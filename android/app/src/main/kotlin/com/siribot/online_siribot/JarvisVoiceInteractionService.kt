package com.siribot.online_siribot

import android.service.voice.VoiceInteractionService
import android.util.Log

/**
 * Android VoiceInteractionService implementation allowing Jarvis to be enrolled
 * as the device's Default Digital Assistant in system Settings.
 */
class JarvisVoiceInteractionService : VoiceInteractionService() {
    companion object {
        private const val TAG = "JarvisVoiceService"
    }

    override fun onReady() {
        super.onReady()
        Log.i(TAG, "[JarvisVoiceInteractionService] onReady - enrolled as system voice interaction service.")
    }

    override fun onShutdown() {
        super.onShutdown()
        Log.i(TAG, "[JarvisVoiceInteractionService] onShutdown")
    }
}
