package org.novrin.remote.net

import java.io.EOFException
import java.io.IOException
import java.net.Socket
import java.util.concurrent.ConcurrentSkipListMap
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLSocket
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ClosedSendChannelException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.novrin.remote.core.Frames
import org.novrin.remote.core.FromHost
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Say

/**
 * One connection to a host whose certificate has been checked. Pings are sent and answered here and never seen outside.
 *
 * The line ends by [close], when the host hangs up, breaks the rules, or is not heard for [SILENCE_MS]. What came
 * before is still given out by [receive], which then throws why it ended: [Problem.BadAnswer], [Problem.CutOff], or
 * [Problem.NotReached] when the host never said welcome. With [outOfMemory] the reason is on this side.
 */
class Line internal constructor(private val raw: Socket, private val ssl: SSLSocket, private val clock: Clock) : AutoCloseable {
    companion object {
        const val PING_MS = 5_000L
        const val SILENCE_MS = 15_000L
        private const val GOODBYE_MS = 1_000L
        /** So many bytes may wait for [receive]; one frame alone always may. */
        const val MAX_WAITING = 32L * 1024 * 1024

        /** Text, a key that goes down, and the clipboard: what people miss when it does not arrive. */
        private fun isMissed(message: JsonObject) = when ((message["t"] as? JsonPrimitive)?.content) {
            "text", "clipboard" -> true
            "key" -> (message["down"] as? JsonPrimitive)?.content == "true"
            else -> false
        }
    }

    private class Incoming(val said: FromHost, val bytes: Int)
    /** Without a [frame] it is a ping. */
    private class Outgoing(val frame: ByteArray?, val isMissed: Boolean = false)

    // A few only: a viewer that cannot follow lets the host wait instead of filling the memory with pictures.
    private val incoming = Channel<Incoming>(8)
    /** The bytes in [incoming]. */
    private val waiting = MutableStateFlow(0L)
    private val outgoing = Channel<Outgoing>(64)
    private val ended = AtomicReference<Problem?>(null)
    @Volatile private var welcomed = false

    /** The line ended because this device had no memory for what came. */
    @Volatile var outOfMemory = false
        private set

    @Volatile private var written = 0L
    /** The number of each ping without an answer, and what was [written] before it. */
    private val asked = ConcurrentSkipListMap<Long, Long>()
    private val had = MutableStateFlow(0L)
    /**
     * How many texts, pressed keys and clipboards the host has surely read: it reads in order, and has answered a ping
     * that went out after them. Anything else it says may have been on its way before.
     */
    val heard: StateFlow<Long> = had.asStateFlow()

    /** When the last bytes came, whole frame or not. */
    @Volatile internal var heardAt = clock.now()
        private set
    /** Not while a frame waits for [receive]: then it is this side that does not listen. */
    @Volatile private var listening = true

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val reader = scope.launch { read() }
    private val writer = scope.launch { write() }

    init {
        scope.launch { ping() }
        scope.launch { watch() }
        // SSLSocket.close may block behind a write that is stuck, so [end] closes the raw socket; this only tidies up.
        CoroutineScope(Dispatchers.IO).launch { joinAll(reader, writer); ssl.closeQuietly() }
    }

    /** The next message or picture; waits for it. */
    suspend fun receive(): FromHost = incoming.receive().run { waiting.update { it - bytes }; said }

    /**
     * Hands [message] over to be sent, in order; waits while many are on their way. Cancelling never cuts a message in
     * two. Throws what [receive] throws once the line has ended, and [Problem.TooLong] for a message no host would take.
     */
    suspend fun send(message: JsonObject) {
        val frame = Frames.json(message)
        try {
            outgoing.send(Outgoing(frame, isMissed(message)))
        } catch (_: ClosedSendChannelException) {
            // When only writing has failed, the host may still have said why: [receive] tells.
            ended.get()?.let { throw it }
        }
    }

    /** Says goodbye, waits a moment until it is sent, and closes. */
    suspend fun bye() {
        try {
            clock.within(GOODBYE_MS) { send(Say.bye()); outgoing.close(); writer.join() }
        } catch (_: Problem) {
            // Closing says it too.
        } finally {
            close()
        }
    }

    /** At once and from any thread; whatever hangs on the line lets go. */
    override fun close() = end(Problem.CutOff)

    private fun end(why: Problem) {
        val problem = if (why == Problem.CutOff && !welcomed) Problem.NotReached else why
        if (!ended.compareAndSet(null, problem)) return
        raw.closeQuietly()
        incoming.close(problem)
        outgoing.close()
        scope.cancel()
    }

    private suspend fun read() {
        try {
            val from = ssl.inputStream
            fun take(size: Int): ByteArray {
                val bytes = ByteArray(size)
                var have = 0
                while (have < size) {
                    val n = from.read(bytes, have, size - have)
                    if (n < 0) throw EOFException()
                    have += n
                    heardAt = clock.now()
                }
                return bytes
            }
            while (true) {
                val header = take(Frames.HEADER)
                val size = Frames.length(header)
                pausing { waiting.first { it == 0L || it + size <= MAX_WAITING } }
                val content = take(size)
                val said = Frames.read(header[0].toInt(), content) ?: continue
                when (said) {
                    // Not waiting for room: with so much unsent, nothing gets through anyway.
                    is FromHost.Ping -> outgoing.trySend(Outgoing(Frames.json(Say.pong(said.n))))
                    is FromHost.Pong -> asked.remove(said.n)?.let { read ->
                        asked.headMap(said.n).clear()
                        had.value = read
                        if (read < written) outgoing.trySend(Outgoing(null))
                    }
                    else -> {
                        if (said is FromHost.Welcome) welcomed = true
                        waiting.update { it + size }
                        pausing { incoming.send(Incoming(said, size)) }
                    }
                }
            }
        } catch (p: Problem) {
            end(p)
        } catch (_: IOException) {
            end(Problem.CutOff)
        } catch (_: OutOfMemoryError) {
            outOfMemory = true
            end(Problem.Internal)
        }
    }

    /** While [wait] waits for [receive], the host is not the silent one. */
    private suspend fun pausing(wait: suspend () -> Unit) {
        listening = false
        wait()
        heardAt = clock.now()
        listening = true
    }

    private suspend fun write() {
        try {
            val to = ssl.outputStream
            var pings = 0L
            fun ping() {
                asked[++pings] = written
                to.write(Frames.json(Say.ping(pings)))
            }
            for (out in outgoing) {
                if (out.frame == null) { ping(); continue }
                to.write(out.frame)
                // Asked at once whether it arrived; while an answer is owed, the reader asks again after it.
                if (out.isMissed) { written++; if (asked.isEmpty()) ping() }
            }
        } catch (_: IOException) {
            // The reader finds out why, and perhaps reads a last word first.
            outgoing.close()
        }
    }

    private suspend fun ping() {
        while (true) {
            clock.sleep(PING_MS)
            outgoing.trySend(Outgoing(null))
        }
    }

    private suspend fun watch() {
        while (true) {
            val left = if (listening) heardAt + SILENCE_MS - clock.now() else SILENCE_MS
            if (left <= 0) return end(Problem.CutOff)
            clock.sleep(left)
        }
    }
}
