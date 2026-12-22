package org.novrin.remote.model

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import org.novrin.remote.core.Jpeg
import org.novrin.remote.core.Picture

/** Makes the surfaces on which pictures are put together: [BitmapPainter] on the phone. */
fun interface Painter {
    /** Null when there is no memory for it. */
    fun blank(width: Int, height: Int): Surface?
}

/** Used by one thread at a time, never the main one. */
interface Surface {
    val width: Int
    val height: Int
    /** Everything of [from], which has the same size. */
    fun copy(from: Surface)
    /** Unpacks the JPEG of [part] into its place; false when it is broken. Its size has been checked. */
    fun draw(part: Picture): Boolean
}

/** A finished picture. Its [surface] stays as it is until a newer picture was given to [Session.shown]. */
class ScreenPicture internal constructor(val surface: Surface, internal val order: Long)

/**
 * Joins the parts that a host sends into whole pictures. All calls come from one thread at a time (the [Session]'s);
 * only the painting is done elsewhere, while [add] waits for it.
 *
 * [seen] answers a number. [broken] is called when only a whole picture helps, so the host has to be asked for one.
 */
internal class Pictures(private val painter: Painter, private val seen: (Long) -> Unit, private val broken: () -> Unit) {
    companion object {
        const val MAX_SIDE = 8192
        const val MAX_PIXELS = 8192 * 4608
        /** The one on the screen, and the two that a host may have on the way. */
        const val SURFACES = 3
        /** A host may round a side up by so much. */
        const val ROUNDING = 16

        fun fits(width: Int, height: Int) = width <= MAX_SIDE && height <= MAX_SIDE && width * height <= MAX_PIXELS
    }

    private val finished = MutableStateFlow<ScreenPicture?>(null)
    val latest: StateFlow<ScreenPicture?> = finished.asStateFlow()

    /** Here the parts are joined; nobody else sees it. */
    private var canvas: Surface? = null
    private var number = -1L
    private var screen = 0
    /** Between the first and the last part of [number]. */
    private var unfinished = false
    /** What is on the [canvas] is of no use: only a whole picture is. */
    private var lost = true
    private var paused = false
    /** The longest side that was asked for in this line. */
    private var largest = 0

    /** Every picture whose surface somebody may still be drawing, or that waits to be used again. */
    private val given = ArrayList<ScreenPicture>()
    private var order = 0L
    private var shown = 0L
    /** Numbers without an answer, with the order of their picture. */
    private val waiting = ArrayList<Pair<Long, Long>>()

    /** A new line, or the first: numbers of the one before mean nothing to it. */
    fun start() {
        largest = 0
        waiting.clear()
        lost = true
    }

    /** The host was asked for pictures of at most [side]. Earlier requests still count, for their pictures may be on the way. */
    fun asked(side: Int) { largest = maxOf(largest, side) }

    /** Until [resume] nothing is painted, and everything answered at once. */
    fun pause() {
        paused = true
        lost = true
        waiting.forEach { seen(it.second) }
        waiting.clear()
    }

    fun resume() { paused = false }

    /** The person sees [picture] now, so older ones are not needed any more. */
    fun shown(picture: ScreenPicture) {
        shown = maxOf(shown, picture.order)
        waiting.filter { it.first <= shown }.forEach { seen(it.second) }
        waiting.removeAll { it.first <= shown }
    }

    suspend fun add(part: Picture) {
        val picture = if (paused) null else join(part)
        if (picture != null) {
            given += picture
            finished.value = picture
            if (!paused) { waiting += picture.order to part.number; return }
        }
        if (part.last) seen(part.number)
    }

    /** The finished picture; null when [part] was not the last one, or of no use. */
    private suspend fun join(part: Picture): ScreenPicture? {
        if (!part.whole && lost) return null
        val follows = part.whole || (part.screen == screen && part.width == canvas?.width && part.height == canvas?.height &&
            part.number == if (unfinished) number else (number + 1) and 0xffffffffL)
        number = part.number
        screen = part.screen
        unfinished = !part.last
        lost = false
        val good = follows && fits(part.width, part.height) && maxOf(part.width, part.height) <= largest + ROUNDING && (!part.whole || (part.w == part.width && part.h == part.height)) &&
            Jpeg.size(part.frame, Picture.JPEG_AT) == part.w to part.h
        // Free is what is older than a picture that was shown. Without room the host sent more than it may.
        val free = if (good && part.last) given.firstOrNull { it.order < shown } else null
        val room = free != null || given.size < SURFACES
        if (free != null) given -= free
        val surface = if (good && (room || !part.last)) withContext(Dispatchers.Default) { paint(part, free?.surface) } else null
        if (surface == null) {
            lost = true
            broken()
            return null
        }
        return if (part.last) ScreenPicture(surface, ++order) else null
    }

    /** Null when [part] is broken; an [OutOfMemoryError] when there is no room. Otherwise the canvas, or for a last part a copy of it, on [free] if that has the right size. */
    private fun paint(part: Picture, free: Surface?): Surface? {
        fun Surface?.orNew() = this?.takeIf { it.width == part.width && it.height == part.height } ?: painter.blank(part.width, part.height) ?: throw OutOfMemoryError()
        val on = canvas.orNew()
        canvas = on
        if (!on.draw(part)) return null
        return if (part.last) free.orNew().also { it.copy(on) } else on
    }
}
