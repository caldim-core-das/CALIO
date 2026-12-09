package com.siribot.online_siribot

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.lang.ref.WeakReference

/**
 * AccessibilityService enabling SiriBot to read the active screen's UI hierarchy
 * and perform tap or scroll actions on behalf of the user.
 */
class SiriBotAccessibilityService : AccessibilityService() {

    data class ScreenElement(
        val index: Int,
        val label: String,
        val isClickable: Boolean,
        val centerX: Int,
        val centerY: Int,
        val bounds: Rect,
        val nodeRef: WeakReference<AccessibilityNodeInfo>
    )

    companion object {
        private const val TAG = "SiriBotAccessibility"
        private const val MAX_ELEMENTS = 40
        private const val MAX_DEPTH = 35

        @Volatile
        var instance: SiriBotAccessibilityService? = null
            private set

        @Volatile
        private var lastSnapshot: List<ScreenElement> = emptyList()

        // Apps where screen reading / tapping is never allowed (money, passwords, system settings).
        private val SENSITIVE_PACKAGES = setOf(
            "com.android.settings",
            "com.android.vending",
            "com.google.android.permissioncontroller",
            "com.android.permissioncontroller",
            "com.google.android.packageinstaller",
            "com.android.packageinstaller",
            "com.google.android.apps.nbu.paisa.user",
            "com.phonepe.app",
            "net.one97.paytm",
            "in.org.npci.upiapp"
        )
        private val SENSITIVE_KEYWORDS = listOf(
            "bank", "upi", "paisa", "phonepe", "paytm", "bhim", "wallet",
            "password", "authenticator", "keepass", "bitwarden", "lastpass",
            "onepassword", "agilebits", "dashlane"
        )

        private val PAYMENT_PACKAGES = setOf(
            "com.google.android.apps.nbu.paisa.user",
            "com.google.android.apps.walletnfcrel",
            "com.phonepe.app",
            "com.phonepe.app.business",
            "net.one97.paytm",
            "com.paytm.business",
            "in.org.npci.upiapp",
            "com.dreamplug.androidapp"
        )
        private val PAYMENT_KEYWORDS = listOf(
            "bank", "upi", "paisa", "phonepe", "paytm", "bhim", "wallet",
            "mobikwik", "freecharge", "yono", "imobile", "axisbank", "hdfc",
            "icici", "kotak", "bobworld", "canara", "pnb", "unionbank"
        )

        fun isPaymentOrBankingPackage(pkg: String?): Boolean {
            if (pkg.isNullOrBlank()) return false
            val p = pkg.lowercase()
            return PAYMENT_PACKAGES.contains(p) || PAYMENT_KEYWORDS.any { p.contains(it) }
        }

        fun isSensitivePackage(pkg: String?): Boolean {
            if (pkg.isNullOrBlank()) return false
            val p = pkg.lowercase()
            return SENSITIVE_PACKAGES.contains(p) ||
                PAYMENT_PACKAGES.contains(p) ||
                SENSITIVE_KEYWORDS.any { p.contains(it) } ||
                PAYMENT_KEYWORDS.any { p.contains(it) }
        }

        private const val PREFS_NAME = "siribot_prefs"
        private const val KEY_PAUSED_FOR_PAYMENT = "accessibility_paused_for_payment"

        fun consumePausedForPaymentFlag(context: Context): Boolean {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val flagged = prefs.getBoolean(KEY_PAUSED_FOR_PAYMENT, false)
            if (flagged) {
                prefs.edit().putBoolean(KEY_PAUSED_FOR_PAYMENT, false).apply()
            }
            return flagged && !isEnabled(context)
        }

        fun isEnabled(context: Context): Boolean {
            if (instance != null) return true
            val enabledServices = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            val target = "${context.packageName}/${SiriBotAccessibilityService::class.java.name}"
            val shortTarget = "${context.packageName}/.${SiriBotAccessibilityService::class.java.simpleName}"
            return enabledServices.contains(target, ignoreCase = true) ||
                enabledServices.contains(shortTarget, ignoreCase = true)
        }

        fun openSettings(context: Context) {
            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            context.startActivity(intent)
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_PAUSED_FOR_PAYMENT, false)
            .apply()
        Log.i(TAG, "[Accessibility] SiriBotAccessibilityService connected")
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val pkg = event?.packageName?.toString()
            ?: rootInActiveWindow?.packageName?.toString()
        if (isPaymentOrBankingPackage(pkg)) {
            Log.i(
                TAG,
                "[Accessibility] Payment/banking app detected ($pkg). Auto-disabling Screen Assistant so transaction can proceed."
            )
            getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_PAUSED_FOR_PAYMENT, true)
                .apply()
            lastSnapshot = emptyList()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                disableSelf()
            }
        }
    }

    override fun onInterrupt() {
        Log.w(TAG, "[Accessibility] SiriBotAccessibilityService interrupted")
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        lastSnapshot = emptyList()
        Log.i(TAG, "[Accessibility] SiriBotAccessibilityService unbound")
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        lastSnapshot = emptyList()
        super.onDestroy()
    }

    private fun blockedResult(pkg: String?): Map<String, Any?> = mapOf(
        "success" to false,
        "blocked" to true,
        "package" to (pkg ?: "unknown"),
        "error" to "Screen control is switched off in this app to protect your privacy " +
            "(banking, payments, passwords or system settings)."
    )

    private fun foregroundIsSensitive(): Boolean =
        isSensitivePackage(rootInActiveWindow?.packageName?.toString())

    fun readScreen(): Map<String, Any?> {
        val root = rootInActiveWindow
            ?: return mapOf(
                "success" to false,
                "error" to "No active window available to read."
            )

        val packageName = root.packageName?.toString() ?: "unknown"
        if (isSensitivePackage(packageName)) {
            lastSnapshot = emptyList()
            return blockedResult(packageName)
        }
        val collected = mutableListOf<ScreenElement>()
        val seenKeys = mutableSetOf<String>()
        val rect = Rect()

        fun hasClickableAncestor(node: AccessibilityNodeInfo?): Boolean {
            var current = node
            var hops = 0
            while (current != null && hops < 5) {
                if (current.isClickable) return true
                current = current.parent
                hops++
            }
            return false
        }

        fun walk(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > MAX_DEPTH || collected.size >= MAX_ELEMENTS) return
            if (!node.isVisibleToUser) return
            if (node.isPassword) return

            val text = node.text?.toString()?.trim() ?: ""
            val desc = node.contentDescription?.toString()?.trim() ?: ""
            val label = when {
                text.isNotEmpty() && desc.isNotEmpty() && !desc.equals(text, ignoreCase = true) ->
                    if (text.length >= desc.length) text else desc
                text.isNotEmpty() -> text
                desc.isNotEmpty() -> desc
                else -> ""
            }

            if (label.isNotEmpty() && label.length >= 2) {
                node.getBoundsInScreen(rect)
                if (!rect.isEmpty && rect.width() > 4 && rect.height() > 4) {
                    val clickable = node.isClickable || hasClickableAncestor(node.parent)
                    val dedupeKey = "${label.lowercase()}|${rect.centerX() / 20}|${rect.centerY() / 20}"
                    if (seenKeys.add(dedupeKey)) {
                        val idx = collected.size + 1
                        collected.add(
                            ScreenElement(
                                index = idx,
                                label = if (label.length > 160) label.take(157) + "..." else label,
                                isClickable = clickable,
                                centerX = rect.centerX(),
                                centerY = rect.centerY(),
                                bounds = Rect(rect),
                                nodeRef = WeakReference(node)
                            )
                        )
                    }
                }
            }

            val childCount = node.childCount
            for (i in 0 until childCount) {
                if (collected.size >= MAX_ELEMENTS) break
                walk(node.getChild(i), depth + 1)
            }
        }

        walk(root, 0)
        lastSnapshot = collected

        val serialized = collected.map { el ->
            mapOf(
                "index" to el.index,
                "text" to el.label,
                "clickable" to el.isClickable,
                "x" to el.centerX,
                "y" to el.centerY
            )
        }

        return mapOf(
            "success" to true,
            "package" to packageName,
            "count" to serialized.size,
            "elements" to serialized
        )
    }

    fun tapItem(
        index: Int?,
        query: String?,
        x: Int?,
        y: Int?,
        callback: (Map<String, Any?>) -> Unit
    ) {
        if (foregroundIsSensitive()) {
            callback(blockedResult(rootInActiveWindow?.packageName?.toString()))
            return
        }
        if (x != null && y != null && x > 0 && y > 0) {
            dispatchTap(x.toFloat(), y.toFloat()) { ok ->
                callback(
                    mapOf(
                        "success" to ok,
                        "x" to x,
                        "y" to y,
                        "message" to if (ok) "Tapped coordinates ($x, $y)." else "Tap gesture failed."
                    )
                )
            }
            return
        }

        // Refresh screen snapshot if empty or when matching by text query
        if (lastSnapshot.isEmpty() || !query.isNullOrBlank()) {
            readScreen()
        }

        val target: ScreenElement? = when {
            index != null && index > 0 -> lastSnapshot.firstOrNull { it.index == index }
            !query.isNullOrBlank() -> {
                val q = query.trim().lowercase()
                lastSnapshot.firstOrNull { it.label.lowercase() == q }
                    ?: lastSnapshot.firstOrNull { it.label.lowercase().contains(q) }
            }
            else -> null
        }

        if (target == null) {
            callback(
                mapOf(
                    "success" to false,
                    "error" to "Could not find matching screen item (index=$index, query=$query)."
                )
            )
            return
        }

        // Try direct AccessibilityNodeInfo click first
        val node = target.nodeRef.get()
        if (node != null) {
            var current: AccessibilityNodeInfo? = node
            var hops = 0
            while (current != null && hops < 5) {
                if (current.isClickable) {
                    if (current.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                        callback(
                            mapOf(
                                "success" to true,
                                "index" to target.index,
                                "tapped" to target.label,
                                "method" to "accessibility_click"
                            )
                        )
                        return
                    }
                    break
                }
                current = current.parent
                hops++
            }
        }

        // Fallback to coordinate gesture tap
        dispatchTap(target.centerX.toFloat(), target.centerY.toFloat()) { ok ->
            callback(
                mapOf(
                    "success" to ok,
                    "index" to target.index,
                    "tapped" to target.label,
                    "x" to target.centerX,
                    "y" to target.centerY,
                    "method" to "gesture_tap",
                    "message" to if (ok) "Tapped \"${target.label}\"." else "Failed to tap \"${target.label}\"."
                )
            )
        }
    }

    fun scrollScreen(direction: String, callback: (Map<String, Any?>) -> Unit) {
        if (foregroundIsSensitive()) {
            callback(blockedResult(rootInActiveWindow?.packageName?.toString()))
            return
        }
        val root = rootInActiveWindow
        if (root == null) {
            callback(mapOf("success" to false, "error" to "No active window available to scroll."))
            return
        }

        val dir = direction.trim().lowercase()
        val action = if (dir == "up" || dir == "left") {
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        } else {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
        }

        fun findScrollable(node: AccessibilityNodeInfo?, depth: Int): AccessibilityNodeInfo? {
            if (node == null || depth > 25) return null
            if (node.isScrollable && node.isVisibleToUser) return node
            for (i in 0 until node.childCount) {
                val found = findScrollable(node.getChild(i), depth + 1)
                if (found != null) return found
            }
            return null
        }

        val scrollable = findScrollable(root, 0)
        if (scrollable != null && scrollable.performAction(action)) {
            callback(mapOf("success" to true, "direction" to dir, "method" to "accessibility_scroll"))
            return
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            callback(mapOf("success" to false, "error" to "Scroll gesture requires Android 7.0+."))
            return
        }

        val dm = resources.displayMetrics
        val cx = dm.widthPixels / 2f
        val startY = if (dir == "up") dm.heightPixels * 0.30f else dm.heightPixels * 0.72f
        val endY = if (dir == "up") dm.heightPixels * 0.72f else dm.heightPixels * 0.30f
        val path = Path().apply {
            moveTo(cx, startY)
            lineTo(cx, endY)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0, 260)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        val dispatched = dispatchGesture(
            gesture,
            object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    mainHandler.post {
                        callback(mapOf("success" to true, "direction" to dir, "method" to "gesture_scroll"))
                    }
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    mainHandler.post {
                        callback(mapOf("success" to false, "error" to "Scroll gesture cancelled."))
                    }
                }
            },
            mainHandler
        )
        if (!dispatched) {
            callback(mapOf("success" to false, "error" to "Could not dispatch scroll gesture."))
        }
    }

    private fun dispatchTap(x: Float, y: Float, onResult: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            onResult(false)
            return
        }
        val path = Path().apply {
            moveTo(x, y)
            lineTo(x + 1f, y + 1f)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0, 50)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        val dispatched = dispatchGesture(
            gesture,
            object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    mainHandler.post { onResult(true) }
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    mainHandler.post { onResult(false) }
                }
            },
            mainHandler
        )
        if (!dispatched) {
            onResult(false)
        }
    }
}
