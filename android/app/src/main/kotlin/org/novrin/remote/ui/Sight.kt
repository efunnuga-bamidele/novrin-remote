package org.novrin.remote.ui

import kotlin.math.abs
import kotlin.math.min

/** A place in the picture, as fractions of it. */
data class Spot(val x: Double, val y: Double)

/** A picture of [across] x [down] pixels in a window of [width] x [height]: fitted, or [zoom] times as large as that. */
data class Sight(val width: Float = 0f, val height: Float = 0f, val across: Int = 0, val down: Int = 0, val zoom: Float = 1f, private val x: Float = 0f, private val y: Float = 0f) {
    companion object {
        const val MOST = 8f

        /** The longer side of the picture to ask for: what the window can show, and more when it is looked at closely. */
        fun side(longest: Int, zoom: Float) = longest.coerceIn(1280, 2560).let { if (zoom > 1.5f) (it * 2).coerceAtMost(3200) else it }
    }

    val isEmpty get() = width <= 0 || height <= 0 || across <= 0 || down <= 0
    private val scale = if (isEmpty) 0f else min(width / across, height / down) * zoom
    val shownWidth = across * scale
    val shownHeight = down * scale
    /** Never a gap beside a picture that is larger than the window; a smaller one is in the middle. */
    val left = place(x, shownWidth, width)
    val top = place(y, shownHeight, height)

    private fun place(at: Float, shown: Float, room: Float) = if (shown <= room) (room - shown) / 2 else at.coerceIn(room - shown, 0f)

    fun holds(px: Float, py: Float) = !isEmpty && px >= left && px <= left + shownWidth && py >= top && py <= top + shownHeight
    /** The nearest place in the picture. */
    fun spot(px: Float, py: Float) = if (isEmpty) Spot(0.0, 0.0) else Spot(((px - left) / shownWidth).toDouble().coerceIn(0.0, 1.0), ((py - top) / shownHeight).toDouble().coerceIn(0.0, 1.0))
    fun xOf(spot: Spot) = left + (spot.x * shownWidth).toFloat()
    fun yOf(spot: Spot) = top + (spot.y * shownHeight).toFloat()

    fun panned(dx: Float, dy: Float) = copy(x = left + dx, y = top + dy)

    /** What is under [px], [py] stays there. */
    fun zoomed(by: Float, px: Float, py: Float): Sight {
        val next = (zoom * by).coerceIn(1f, MOST)
        val k = next / zoom
        return copy(zoom = next, x = px - (px - left) * k, y = py - (py - top) * k)
    }

    /** Moved just so far that [spot] is not nearer to an edge than [margin]. */
    fun showing(spot: Spot, margin: Float): Sight {
        fun by(at: Float, room: Float) = min(margin, room / 2).let { m -> at.coerceIn(m, room - m) - at }
        return if (isEmpty) this else panned(by(xOf(spot), width), by(yOf(spot), height))
    }

    /** Another window or another picture. A picture of the same shape keeps its zoom and its middle. */
    fun sized(width: Float, height: Float, across: Int, down: Int): Sight {
        val fresh = Sight(width, height, across, down)
        if (isEmpty || fresh.isEmpty || abs(this.across.toFloat() / this.down * down / across - 1) > .02f) return fresh
        val middle = spot(this.width / 2, this.height / 2)
        val next = fresh.copy(zoom = zoom)
        return next.copy(x = width / 2 - (middle.x * next.shownWidth).toFloat(), y = height / 2 - (middle.y * next.shownHeight).toFloat())
    }
}
