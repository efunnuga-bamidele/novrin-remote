package org.novrin.remote.model

import kotlin.math.truncate
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Say
import org.novrin.remote.net.Clock
import org.novrin.remote.net.Line

/**
 * What goes out on one line: one queue, and beside it the newest move of the pointer. Moves are joined, and always
 * leave before any later input. It also knows what is held down. All calls come from one thread at a time.
 */
internal class Outbox(private val clock: Clock) {
    companion object { const val MOVE_MS = 8L }

    private val queue = ArrayDeque<JsonObject>()
    private var move: JsonObject? = null
    /** A move has just left. */
    private var resting = false
    private val more = Channel<Unit>(Channel.CONFLATED)

    private val keys = LinkedHashSet<String>()
    private val buttons = LinkedHashSet<MouseButton>()
    private var x = 0.5
    private var y = 0.5
    private var restX = 0.0
    private var restY = 0.0

    /** Sends until [line] ends or this is cancelled. */
    suspend fun run(line: Line): Unit = coroutineScope {
        try {
            while (true) {
                val message = next()
                if (message == null) more.receive() else line.send(message)
            }
        } catch (_: Problem) {
            // [Line.receive] tells why.
        }
    }

    private fun CoroutineScope.next(): JsonObject? {
        queue.removeFirstOrNull()?.let { return it }
        val next = move?.takeIf { !resting } ?: return null
        move = null
        resting = true
        launch { clock.sleep(MOVE_MS); resting = false; more.trySend(Unit) }
        return next
    }

    /** Something that is no input. */
    fun say(message: JsonObject) {
        queue += message
        more.trySend(Unit)
    }

    fun input(message: JsonObject) {
        move?.let(queue::add)
        move = null
        say(message)
    }

    fun move(x: Double, y: Double) {
        this.x = x
        this.y = y
        move = Say.move(x, y)
        more.trySend(Unit)
    }

    /** Letting go of what is not held is not sent: [letGo] did it already. */
    fun button(button: MouseButton, down: Boolean, x: Double, y: Double, clicks: Int) {
        this.x = x
        this.y = y
        if (down) buttons += button else if (!buttons.remove(button)) return
        input(Say.button(button, down, x, y, clicks))
    }

    fun key(key: String, down: Boolean) {
        if (down) keys += key else if (!keys.remove(key)) return
        input(Say.key(key, down))
    }

    /** Whole lines only; what is left over counts next time. */
    fun scroll(dx: Double, dy: Double) {
        if (!dx.isFinite() || !dy.isFinite()) return
        restX += dx
        restY += dy
        // Adding 0.0 makes 0.0 of -0.0.
        val linesX = truncate(restX) + 0.0
        val linesY = truncate(restY) + 0.0
        restX -= linesX
        restY -= linesY
        if (linesX != 0.0 || linesY != 0.0) input(Say.scroll(linesX, linesY))
    }

    /** Everything that is down goes up, and what was only begun is forgotten. */
    fun letGo() {
        buttons.forEach { input(Say.button(it, false, x, y)) }
        // The last one down first, so a letter goes up before its modifier.
        keys.toList().asReversed().forEach { input(Say.key(it, false)) }
        buttons.clear()
        keys.clear()
        move = null
        restX = 0.0
        restY = 0.0
    }
}
