package com.siribot.online_siribot

import android.content.Context
import android.graphics.ImageDecoder
import android.graphics.PixelFormat
import android.graphics.drawable.AnimatedImageDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.view.WindowManager
import android.widget.ImageView
import android.widget.TextView

/**
 * Manages the native floating Android overlay (TYPE_APPLICATION_OVERLAY)
 * displaying the animated voice orb and live streaming transcription when
 * SiriBot detects "Three" while in the background.
 */
object FloatingOverlayManager {
    private const val TAG = "FloatingOverlayManager"

    private var appContext: Context? = null
    private var windowManager: WindowManager? = null
    private var overlayView: View? = null
    private var isShowing: Boolean = false

    private var orbImageView: ImageView? = null
    private var transcriptTextView: TextView? = null
    private var animatedOrbDrawable: Drawable? = null

    private var onOrbTapCallback: (() -> Unit)? = null
    private var onCancelCallback: (() -> Unit)? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    fun init(context: Context) {
        appContext = context.applicationContext
        windowManager = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        Log.i(TAG, "[FloatingOverlayManager] Initialized with Application context")
    }

    fun setCallbacks(onTap: () -> Unit, onCancel: () -> Unit) {
        onOrbTapCallback = onTap
        onCancelCallback = onCancel
    }

    fun isOverlayVisible(): Boolean = isShowing

    fun showOverlay() {
        mainHandler.post {
            val context = appContext ?: return@post
            if (isShowing) {
                Log.d(TAG, "[FloatingOverlayManager] Overlay is already visible")
                return@post
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                if (!Settings.canDrawOverlays(context)) {
                    Log.w(TAG, "[FloatingOverlayManager] Overlay permission not granted; cannot display overlay")
                    return@post
                }
            }

            try {
                val inflater = LayoutInflater.from(context)
                val view = inflater.inflate(R.layout.floating_voice_orb_overlay, null)
                overlayView = view

                orbImageView = view.findViewById(R.id.overlay_voice_orb_image)
                transcriptTextView = view.findViewById(R.id.overlay_transcript_text)
                val closeButton = view.findViewById<ImageView>(R.id.overlay_btn_close)
                val orbContainer = view.findViewById<View>(R.id.overlay_orb_container)

                // Load native animated WebP from Flutter assets
                loadAnimatedOrbAsset(context, orbImageView)

                // Wire click listeners
                orbContainer.setOnClickListener {
                    Log.i(TAG, "[FloatingOverlayManager] Voice orb tapped; invoking onTap callback")
                    onOrbTapCallback?.invoke()
                }

                closeButton.setOnClickListener {
                    Log.i(TAG, "[FloatingOverlayManager] Close button tapped; invoking onCancel callback")
                    onCancelCallback?.invoke()
                    hideOverlay()
                }

                val wm = windowManager ?: context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                windowManager = wm

                val metrics = context.resources.displayMetrics
                val density = metrics.density
                val maxAllowedWidth = (metrics.widthPixels - (32 * density).toInt()).coerceAtLeast((200 * density).toInt())
                val widthPx = (290 * density).toInt().coerceAtMost(maxAllowedWidth)

                val layoutParams = WindowManager.LayoutParams(
                    widthPx,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                    else
                        WindowManager.LayoutParams.TYPE_PHONE,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                        WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
                    y = (120 * density).toInt()
                }

                wm.addView(view, layoutParams)
                isShowing = true
                Log.i(TAG, "[FloatingOverlayManager] Floating overlay displayed successfully")
            } catch (e: Exception) {
                Log.e(TAG, "[FloatingOverlayManager] Error displaying floating overlay: ${e.message}", e)
                isShowing = false
                try {
                    (animatedOrbDrawable as? android.graphics.drawable.Animatable)?.stop()
                } catch (_: Exception) {}
                animatedOrbDrawable = null
                overlayView = null
                orbImageView = null
                transcriptTextView = null
            }
        }
    }

    private fun loadAnimatedOrbAsset(context: Context, targetView: ImageView?) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                // Flutter assets are extracted into assets/flutter_assets/... in the APK
                val assetPath = "flutter_assets/assets/images/voice_orb.webp"
                val source = ImageDecoder.createSource(context.assets, assetPath)
                val drawable = ImageDecoder.decodeDrawable(source)
                animatedOrbDrawable = drawable
                targetView?.setImageDrawable(drawable)

                if (drawable is AnimatedImageDrawable) {
                    drawable.repeatCount = AnimatedImageDrawable.REPEAT_INFINITE
                    drawable.start()
                    Log.i(TAG, "[FloatingOverlayManager] AnimatedImageDrawable started successfully for voice_orb.webp")
                } else {
                    Log.d(TAG, "[FloatingOverlayManager] WebP decoded as standard Drawable: ${drawable.javaClass.simpleName}")
                }
            } else {
                targetView?.setImageResource(R.mipmap.ic_launcher)
            }
        } catch (e: Exception) {
            Log.w(TAG, "[FloatingOverlayManager] Failed to load voice_orb.webp asset directly: ${e.message}")
            targetView?.setImageResource(R.mipmap.ic_launcher)
        }
    }

    fun updateOverlay(transcript: String?, isFinal: Boolean, energy: Double, status: String?) {
        mainHandler.post {
            if (!isShowing) return@post

            transcriptTextView?.let { tv ->
                if (!transcript.isNullOrBlank()) {
                    tv.text = transcript
                    if (status == "error") {
                        tv.setTextColor(0xFFFF6B6B.toInt()) // Truthful red indicator for error state
                    } else {
                        tv.setTextColor(if (isFinal) 0xFFFFFFFF.toInt() else 0xFFE9D5FF.toInt())
                    }
                } else if (!status.isNullOrBlank()) {
                    tv.text = when (status) {
                        "connecting" -> "Connecting to SiriBot..."
                        "stopping" -> "Processing command..."
                        "speaking" -> "Speaking response..."
                        "ready" -> "Listening for wake-word..."
                        "error" -> "Wake-word detection unavailable"
                        else -> "Listening for your command..."
                    }
                    tv.setTextColor(if (status == "error") 0xFFFF6B6B.toInt() else 0xFFFFFFFF.toInt())
                }
            }

            // Energy reactive subtle scale
            orbImageView?.let { iv ->
                val clampedEnergy = energy.coerceIn(0.0, 1.0)
                val scale = 1.0f + (clampedEnergy * 0.10f).toFloat()
                iv.scaleX = scale
                iv.scaleY = scale
            }
        }
    }

    fun hideOverlay() {
        mainHandler.post {
            if (!isShowing) return@post
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    (animatedOrbDrawable as? AnimatedImageDrawable)?.stop()
                }
                animatedOrbDrawable = null

                overlayView?.let { view ->
                    windowManager?.removeView(view)
                    Log.i(TAG, "[FloatingOverlayManager] Floating overlay removed from WindowManager")
                }
            } catch (e: Exception) {
                Log.w(TAG, "[FloatingOverlayManager] Error removing overlay: ${e.message}")
            } finally {
                overlayView = null
                orbImageView = null
                transcriptTextView = null
                isShowing = false
            }
        }
    }
}
