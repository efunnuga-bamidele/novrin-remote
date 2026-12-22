package org.novrin.remote.ui

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.math.abs
import kotlin.math.hypot
import org.novrin.remote.core.MouseButton

/** What fingers and a mouse do to the computer. */
interface Hands {
    fun move(to: Spot)
    fun button(button: MouseButton, down: Boolean, at: Spot, clicks: Int)
    /** In lines, positive when the content moves right or down. */
    fun scroll(dx: Double, dy: Double)
    /** A long press counts now. */
    fun felt()
}

data class Finger(val id: Long, val x: Float, val y: Float)

/** Counts clicks at one place that follow each other quickly. */
private class Clicks(private val near: Float) {
    private var at = 0L
    private var x = 0f
    private var y = 0f
    private var count = 0
    fun next(px: Float, py: Float, now: Long): Int {
        count = if (count in 1..2 && now - at <= Fingers.DOUBLE_MS && hypot(px - x, py - y) <= near) count + 1 else 1
        at = now; x = px; y = py
        return count
    }
}

/**
 * Turns touches into what a mouse does, and into zooming and moving the picture. It gets every finger that is down, each
 * time that something changes, and [held] when [HOLD_MS] have gone by. [slop] is how far a resting finger may wander,
 * [line] how far two fingers go to scroll one line; everything is in pixels of the window and milliseconds.
 */
@Stable
class Fingers(private val slop: Float, private val line: Float, private val hands: Hands) {
    companion object {
        const val HOLD_MS = 500L
        const val DOUBLE_MS = 350L
        const val TAP_MS = 350L
        /** The second finger of a pinch may come so much later without a drag having begun. */
        const val ALONE_MS = 60L
    }

    private enum class Doing { Nothing, Waiting, Pointing, Dragging, Panning, Two, Lifting, Pinching, Scrolling, Over }

    var sight by mutableStateOf(Sight())
    /** Where the pointer of the touchpad is. */
    var pointer by mutableStateOf(Spot(.5, .5))
        private set
    /** One finger moves the pointer, instead of touching what is under it. */
    var touchpad = false
        set(value) { if (field != value) cancel(); field = value }
    /** Without it fingers only move the picture. */
    var mayControl = false
        set(value) { if (field != value) cancel(); field = value }

    private var doing = Doing.Nothing
    private var from = Finger(0, 0f, 0f)
    private var last = from
    private var begun = 0L
    private var pair: Pair<Finger, Finger>? = null
    private var firstPair: Pair<Finger, Finger>? = null
    private val clicks = Clicks(slop * 3)

    /** When [held] has to be called, if nothing changes until then. */
    val holdAt: Long? get() = if (doing == Doing.Waiting && mayControl) begun + HOLD_MS else null

    fun touch(down: List<Finger>, now: Long) {
        when (doing) {
            Doing.Nothing -> if (down.size == 1) { from = down[0]; last = from; begun = now; doing = Doing.Waiting } else if (down.size > 1) { begun = now; two(down) }
            Doing.Waiting, Doing.Pointing, Doing.Panning ->
                if (down.size > 1) two(down) else down.firstOrNull()?.let { one(it, now) }
            Doing.Dragging -> down.find { it.id == from.id }.let { if (it == null) drop() else drag(it) }
            Doing.Two, Doing.Pinching, Doing.Scrolling -> {
                val a = down.find { it.id == pair!!.first.id }
                val b = down.find { it.id == pair!!.second.id }
                if (a != null && b != null) both(a, b) else doing = if (doing == Doing.Two) Doing.Lifting else Doing.Over
            }
            Doing.Lifting, Doing.Over -> Unit
        }
        if (down.isEmpty()) {
            if (doing == Doing.Waiting) tap(now)
            else if (doing == Doing.Lifting && now - begun <= TAP_MS) firstPair!!.first.let { click(MouseButton.Right, it, 1) }
            doing = Doing.Nothing
        }
    }

    /** The finger rested. */
    fun held() {
        if (holdAt == null) return
        val at = if (touchpad) pointer else sight.spot(from.x, from.y)
        if (!touchpad && !sight.holds(from.x, from.y)) { doing = Doing.Over; return }
        hands.felt()
        if (touchpad) { hands.button(MouseButton.Left, true, at, 1); doing = Doing.Dragging }
        else { click(MouseButton.Right, from, 1); doing = Doing.Over }
    }

    /** What is held goes up; the fingers that are down do nothing more. */
    fun cancel() {
        if (doing == Doing.Dragging) drop()
        if (doing != Doing.Nothing) doing = Doing.Over
    }

    /** The fingers are gone without a word. */
    fun gone() { cancel(); doing = Doing.Nothing }

    /** The mouse was elsewhere. */
    fun pointAt(spot: Spot) { pointer = spot }

    private fun drop() { hands.button(MouseButton.Left, false, if (touchpad) pointer else sight.spot(last.x, last.y), 1); doing = Doing.Over }

    private fun tap(now: Long) {
        if (!mayControl) return
        // On the touchpad all taps are at the pointer, wherever the finger is
        val n = if (touchpad) clicks.next(xOfPointer(), yOfPointer(), now) else clicks.next(from.x, from.y, now)
        click(MouseButton.Left, from, n)
    }

    private fun xOfPointer() = (pointer.x * 10_000 * slop).toFloat()
    private fun yOfPointer() = (pointer.y * 10_000 * slop).toFloat()

    private fun click(button: MouseButton, finger: Finger, n: Int) {
        if (!mayControl || (!touchpad && !sight.holds(finger.x, finger.y))) return
        val at = if (touchpad) pointer else sight.spot(finger.x, finger.y)
        hands.button(button, true, at, n)
        hands.button(button, false, at, n)
    }

    private fun one(finger: Finger, now: Long) {
        if (doing == Doing.Waiting) {
            if (hypot(finger.x - from.x, finger.y - from.y) <= slop) return
            when {
                !mayControl -> doing = Doing.Panning
                touchpad -> { doing = Doing.Pointing; last = finger; return }
                now - begun < ALONE_MS -> return
                !sight.holds(from.x, from.y) -> { doing = Doing.Over; return }
                else -> { hands.button(MouseButton.Left, true, sight.spot(from.x, from.y), 1); doing = Doing.Dragging; drag(finger); return }
            }
        }
        if (doing == Doing.Panning) sight = sight.panned(finger.x - last.x, finger.y - last.y) else point(finger)
        last = finger
    }

    private fun drag(finger: Finger) {
        if (touchpad) point(finger) else hands.move(sight.spot(finger.x, finger.y))
        last = finger
    }

    private fun point(finger: Finger) {
        if (sight.isEmpty) return
        pointer = Spot((pointer.x + (finger.x - last.x) * SPEED / sight.shownWidth).coerceIn(0.0, 1.0), (pointer.y + (finger.y - last.y) * SPEED / sight.shownHeight).coerceIn(0.0, 1.0))
        sight = sight.showing(pointer, line * 2)
        hands.move(pointer)
    }

    private fun two(down: List<Finger>) { firstPair = down[0] to down[1]; pair = firstPair; doing = Doing.Two }

    private fun both(a: Finger, b: Finger) {
        val (a0, b0) = pair!!
        val (a1, b1) = firstPair!!
        fun apart(p: Finger, q: Finger) = hypot(p.x - q.x, p.y - q.y)
        val x = (a.x + b.x) / 2
        val y = (a.y + b.y) / 2
        if (doing == Doing.Two) {
            val pinched = abs(apart(a, b) - apart(a1, b1))
            val moved = hypot(x - (a1.x + b1.x) / 2, y - (a1.y + b1.y) / 2)
            if (pinched <= slop && moved <= slop) return
            // Moving a picture that is larger than the window is what pinching does without a change of size
            doing = if (pinched > moved || !mayControl || (!touchpad && sight.zoom > 1f)) Doing.Pinching else Doing.Scrolling
            if (doing == Doing.Scrolling && !touchpad) hands.move(sight.spot(x, y))
        }
        val dx = x - (a0.x + b0.x) / 2
        val dy = y - (a0.y + b0.y) / 2
        if (doing == Doing.Scrolling) hands.scroll((dx / line).toDouble(), (dy / line).toDouble())
        else sight = sight.panned(dx, dy).zoomed(if (apart(a0, b0) > 0) apart(a, b) / apart(a0, b0) else 1f, x, y)
        pair = a to b
    }
}

private const val SPEED = 1.4

/** A real mouse. Its pointer is where it is; [Sight] says what is under it. */
class Mouse(near: Float, private val hands: Hands) {
    private val held = LinkedHashMap<MouseButton, Int>()
    private val clicks = Clicks(near)

    /** Null where there is no picture. */
    fun mouse(sight: Sight, x: Float, y: Float, down: Set<MouseButton>, now: Long): Spot? {
        val inside = sight.holds(x, y)
        if (!inside && held.isEmpty()) return null
        val at = sight.spot(x, y)
        val (up, new) = (held.keys - down) to (down - held.keys)
        if (up.isEmpty() && new.isEmpty()) hands.move(at)
        for (b in up) hands.button(b, false, at, held.remove(b)!!)
        if (inside) for (b in new) { held[b] = if (b == MouseButton.Left) clicks.next(x, y, now) else 1; hands.button(b, true, at, held.getValue(b)) }
        return at
    }

    fun gone(at: Spot) { for ((b, n) in held) hands.button(b, false, at, n); held.clear() }
}
