package com.siribot.online_siribot

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Debug BroadcastReceiver to trigger and update the native floating voice orb overlay
 * for automated multi-app overlay verification across external applications.
 */
class OverlayTestReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "OverlayTestReceiver"
        const val ACTION_SHOW_OVERLAY = "com.siribot.online_siribot.SHOW_OVERLAY"
        const val ACTION_UPDATE_OVERLAY = "com.siribot.online_siribot.UPDATE_OVERLAY"
        const val ACTION_HIDE_OVERLAY = "com.siribot.online_siribot.HIDE_OVERLAY"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        Log.i(TAG, "[OverlayTestReceiver] onReceive: $action")
        when (action) {
            ACTION_SHOW_OVERLAY -> {
                val transcript = intent.getStringExtra("transcript") ?: "Listening for your command..."
                val isFinal = intent.getBooleanExtra("isFinal", false)
                val energy = intent.getDoubleExtra("energy", 0.5)
                val status = intent.getStringExtra("status") ?: "listening"
                FloatingOverlayManager.init(context.applicationContext)
                FloatingOverlayManager.showOverlay()
                FloatingOverlayManager.updateOverlay(transcript, isFinal, energy, status)
            }
            ACTION_UPDATE_OVERLAY -> {
                val transcript = intent.getStringExtra("transcript")
                val isFinal = intent.getBooleanExtra("isFinal", false)
                val energy = intent.getDoubleExtra("energy", 0.0)
                val status = intent.getStringExtra("status")
                FloatingOverlayManager.updateOverlay(transcript, isFinal, energy, status)
            }
            ACTION_HIDE_OVERLAY -> {
                FloatingOverlayManager.hideOverlay()
            }
        }
    }
}
