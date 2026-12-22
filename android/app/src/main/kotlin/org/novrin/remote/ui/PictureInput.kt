package org.novrin.remote.ui

import android.view.InputDevice
import android.view.MotionEvent
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.*
import org.novrin.remote.core.MouseButton

private val PointerButtons.pressed get() = buildSet {
    if (isPrimaryPressed) add(MouseButton.Left)
    if (isSecondaryPressed) add(MouseButton.Right)
    if (isTertiaryPressed) add(MouseButton.Middle)
}

/** Hands what touches, a mouse and a hardware touchpad do to [fingers], [mouse] and [hands]. [line] as in [Fingers]. */
internal fun Modifier.pictureInput(fingers: Fingers, mouse: Mouse, hands: Hands, line: Float) = pointerInput(fingers, mouse, hands) {
    awaitPointerEventScope {
        var now = 0L
        var mouseAt = Spot(.5, .5)
        var swipe: Offset? = null
        try {
            while (true) {
                val event = when (val hold = fingers.holdAt) {
                    null -> awaitPointerEvent()
                    else -> if (hold <= now) null else withTimeoutOrNull(hold - now) { awaitPointerEvent() }
                }
                if (event == null) { fingers.held(); continue }
                val first = event.changes.first()
                val (x, y) = first.position
                val real = event.motionEvent
                now = first.uptimeMillis
                if (real != null && event.classification == TWO_FINGER_SWIPE) {
                    // A hardware touchpad (Android 14 and later): Android moves one finger that nobody has on the screen
                    val to = Offset(real.x, real.y)
                    val from = swipe
                    if (from == null) { fingers.gone(); if (fingers.sight.holds(x, y)) hands.move(fingers.sight.spot(x, y)) }
                    else if (to != from) hands.scroll(((to.x - from.x) / line).toDouble(), ((to.y - from.y) / line).toDouble())
                    swipe = if (real.actionMasked == MotionEvent.ACTION_UP || real.actionMasked == MotionEvent.ACTION_CANCEL) null else to
                } else if (event.type == PointerEventType.ScaleChange) {
                    fingers.sight = fingers.sight.zoomed(first.scaleFactor, x, y)
                } else if (first.type == PointerType.Mouse || (real?.isFromSource(InputDevice.SOURCE_MOUSE) == true && event.classification != PINCH)) {
                    if (event.type == PointerEventType.Scroll) {
                        // Compose counts down and right as positive, a Session up and left
                        if (fingers.sight.holds(x, y)) { hands.move(fingers.sight.spot(x, y)); first.scrollDelta.let { hands.scroll(-it.x.toDouble(), -it.y.toDouble()) } }
                    } else if (event.type != PointerEventType.Exit) {
                        mouse.mouse(fingers.sight, x, y, event.buttons.pressed, now)?.let { mouseAt = it; fingers.pointAt(it) }
                    }
                } else if (event.changes.any { it.isConsumed && it.changedToUpIgnoreConsumed() }) fingers.gone() // Android took the touch away
                else fingers.touch(event.changes.filter { it.pressed }.map { Finger(it.id.value, it.position.x, it.position.y) }, now)
                event.changes.forEach { it.consume() }
            }
        } finally {
            fingers.gone()
            mouse.gone(mouseAt)
        }
    }
}

// MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE and _PINCH, which came with Android 14
private const val TWO_FINGER_SWIPE = 3
private const val PINCH = 5
