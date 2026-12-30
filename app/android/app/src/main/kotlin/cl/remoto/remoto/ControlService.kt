package cl.remoto.remoto

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.graphics.Point
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/** Ejecuta en este teléfono los toques y el texto que llegan del otro equipo. */
class ControlService : AccessibilityService() {
    override fun onServiceConnected() {
        instance = this
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    // Solo se usan gestos y el campo con foco; no se observan eventos.
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    /** Las coordenadas van de 0 a 1 sobre la pantalla completa. */
    fun gesture(points: List<Double>, ms: Long) {
        val size = Point()
        @Suppress("DEPRECATION")
        (getSystemService(Context.WINDOW_SERVICE) as WindowManager)
            .defaultDisplay.getRealSize(size)
        fun x(i: Int) = (points[i] * (size.x - 1)).toFloat()
        fun y(i: Int) = (points[i + 1] * (size.y - 1)).toFloat()
        if (points.size < 2) return
        val path = Path().apply { moveTo(x(0), y(0)) }
        for (i in 2 until points.size - 1 step 2) path.lineTo(x(i), y(i))
        val stroke = GestureDescription.StrokeDescription(path, 0, ms)
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun navigate(action: String?) {
        val id = when (action) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents" -> GLOBAL_ACTION_RECENTS
            else -> return
        }
        performGlobalAction(id)
    }

    private fun focused(): AccessibilityNodeInfo? =
        findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }

    private fun edit(change: (text: String, start: Int, end: Int) -> Pair<String, Int>) {
        val node = focused() ?: return
        val hint = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && node.isShowingHintText
        val text = if (hint) "" else node.text?.toString().orEmpty()
        val a = node.textSelectionStart.takeIf { it in 0..text.length } ?: text.length
        val b = node.textSelectionEnd.takeIf { it in 0..text.length } ?: text.length
        val (next, cursor) = change(text, minOf(a, b), maxOf(a, b))
        node.performAction(
            AccessibilityNodeInfo.ACTION_SET_TEXT,
            Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, next)
            },
        )
        node.performAction(
            AccessibilityNodeInfo.ACTION_SET_SELECTION,
            Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, cursor)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, cursor)
            },
        )
    }

    fun type(s: String) = edit { text, start, end ->
        text.replaceRange(start, end, s) to start + s.length
    }

    fun backspace() = edit { text, start, end ->
        val from = if (start == end && start > 0) text.offsetByCodePoints(start, -1) else start
        text.removeRange(from, end) to from
    }

    fun enter() {
        val node = focused() ?: return
        if (node.isMultiLine) {
            type("\n")
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
        }
    }

    companion object {
        var instance: ControlService? = null
            private set
    }
}
