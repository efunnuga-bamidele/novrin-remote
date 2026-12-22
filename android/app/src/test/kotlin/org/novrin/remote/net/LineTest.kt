package org.novrin.remote.net

import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.novrin.remote.core.FromHost
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.Picture
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Say

class LineTest {
    private val clock = HandClock()
    private val dial = Dial(clock)
    private val host = FakeHost()
    @AfterEach fun close(): Unit = host.close()

    private fun test(block: suspend CoroutineScope.() -> Unit): Unit = runBlocking(Dispatchers.Default) { withTimeout(20_000) { block() } }
    private suspend fun problem(block: suspend () -> Unit): Problem? = try { block(); null } catch (p: Problem) { p }
    private suspend fun CoroutineScope.opened(): Pair<Line, FakeHost.Viewer> {
        val opened = async { dial.open(host.address, host.fingerprint, FakeHost.TOKEN, 2560) }
        val viewer = host.next().also { it.welcome() }
        return opened.await().line to viewer
    }

    @Test fun `hello, welcome, and messages both ways`(): Unit = test {
        val opening = async { dial.open(host.address, host.fingerprint, FakeHost.TOKEN, 2560, takeOver = true) }
        val viewer = host.next()
        assertEquals(Say.hello(FakeHost.TOKEN, 2560, takeOver = true), viewer.welcome())
        val opened = opening.await()
        assertEquals(HostSystem.Linux to "Desk", opened.welcome.system to opened.welcome.hostName)
        opened.line.use { line ->
            line.send(Say.pause())
            assertEquals(Say.pause(), viewer.read())
            viewer.say("""{"t":"unknown"}""")
            viewer.picture(7, ByteArray(100_000) { 5 })
            viewer.say("""{"t":"clipboard","text":"${"a".repeat(100_000)}"}""")
            assertEquals(7L to 100_000, (line.receive() as Picture).let { it.number to it.jpegBytes })
            assertEquals(100_000, (line.receive() as FromHost.Clipboard).text.length)
        }
        assertNull(viewer.read())
    }

    @Test fun `another certificate gets not one byte`(): Unit = test {
        assertEquals(Problem.OtherCertificate, problem { dial.open(host.address, "ab".repeat(32), FakeHost.TOKEN, 1).line.close() })
        awaitTrue("the end of the connection") { host.turnedAway.get() == 1 || host.next().read() == null }
        assertEquals(1, host.knocks.get())
    }

    @Test fun `the certificate of an unknown host can be asked for`(): Unit = test {
        assertEquals(host.fingerprint, dial.fingerprint(host.address))
    }

    @Test fun `who is not there, and who is somebody else`(): Unit = test {
        val nobody = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        assertEquals(Problem.NotReached, problem { dial.line(HostAddress.of("127.0.0.1", nobody)!!, host.fingerprint) })
        for ((answer, expected) in listOf("HTTP/1.1 400 Bad Request\r\n\r\n" to Problem.BadAnswer, "" to Problem.NotReached)) {
            ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { door ->
                thread(isDaemon = true) { door.accept().use { s -> s.getInputStream().read(ByteArray(4096)); s.getOutputStream().write(answer.toByteArray()) } }
                assertEquals(expected, problem { dial.line(HostAddress.of("127.0.0.1", door.localPort)!!, host.fingerprint) }, answer)
            }
        }
    }

    @Test fun `errors instead of welcome`(): Unit = test {
        for ((code, expected) in listOf("unauthorized" to Problem.Unauthorized, "busy" to Problem.Busy, "not_home_network" to Problem.NotHomeNetwork)) {
            val got = async { problem { dial.open(host.address, host.fingerprint, FakeHost.TOKEN, 1) } }
            host.next().run { read(); error(code); hangUp() }
            assertEquals(expected, got.await())
        }
    }

    @Test fun `a line that ends before welcome was not reached, one that ends later was cut off`(): Unit = test {
        val got = async { problem { dial.open(host.address, host.fingerprint, FakeHost.TOKEN, 1) } }
        host.next().run { read(); hangUp() }
        assertEquals(Problem.NotReached, got.await())

        val (line, viewer) = opened()
        viewer.say("""{"t":"bye","why":"taken_over"}""")
        viewer.hangUp()
        assertEquals(FromHost.Bye(FromHost.Why.TakenOver), line.receive())
        assertEquals(Problem.CutOff, problem { line.receive() })
        assertEquals(Problem.CutOff, problem { line.send(Say.pause()) })
    }

    @Test fun `a host that breaks the rules is left`(): Unit = test {
        val broken = listOf<(FakeHost.Viewer) -> Unit>(
            { it.frame(3, ByteArray(1)) },
            { it.say("{") },
            { it.raw(byteArrayOf(2, 1, 0, 0, 1)) },
            { it.say("""{"t":"state","x":"${"a".repeat(70_000)}"}""") },
        )
        for (breaks in broken) {
            val (line, viewer) = opened()
            breaks(viewer)
            assertEquals(Problem.BadAnswer, problem { line.receive() })
            assertNull(viewer.read())
        }
    }

    @Test fun `pings go out every five seconds and are answered`(): Unit = test {
        val (line, viewer) = opened()
        for (n in 1L..2L) {
            clock.awaitSleeper(Line.PING_MS)
            clock.move(Line.PING_MS)
            assertEquals(Say.ping(n), viewer.readAny())
        }
        viewer.say("""{"t":"ping","n":41}""")
        assertEquals(Json.parseToJsonElement("""{"t":"pong","n":41}"""), viewer.readAny())
        line.close()
    }

    @Test fun `silence ends the line after fifteen seconds, not before`(): Unit = test {
        val (line, _) = opened()
        clock.awaitSleeper(Line.SILENCE_MS)
        val end = async { problem { line.receive() } }
        clock.move(Line.SILENCE_MS - 1)
        clock.awaitSleeper(1)
        assertTrue(end.isActive)
        clock.move(1)
        assertEquals(Problem.CutOff, end.await())
    }

    @Test fun `a long picture on a slow line is not silence`(): Unit = test {
        val (line, viewer) = opened()
        clock.awaitSleeper(Line.SILENCE_MS)
        val got = async { line.receive() }
        val content = ByteArray(24 + 10).also { it[9] = 1; it[11] = 1; it[17] = 1; it[19] = 1 } // one point wide and high
        viewer.raw(byteArrayOf(2, 0, 0, 0, content.size.toByte()))
        for (byte in content) {
            clock.move(Line.SILENCE_MS - 1)
            viewer.raw(byteArrayOf(byte))
            awaitTrue("the byte") { line.heardAt == clock.now() || got.isCompleted }
        }
        assertEquals(10, (got.await() as Picture).jpegBytes)
        line.close()
    }

    @Test fun `a viewer that does not follow does not end its own line`(): Unit = test {
        val (line, viewer) = opened()
        repeat(20) { viewer.say("""{"t":"state","state":"open","n":$it}""") }
        clock.awaitSleeper(Line.SILENCE_MS)
        Thread.sleep(100) // the reader now waits for room
        clock.move(Line.SILENCE_MS)
        clock.awaitSleeper(Line.SILENCE_MS)
        repeat(20) { assertEquals(FromHost.State(locked = false, input = true), line.receive()) }
        line.close()
    }

    @Test fun `no answer to TLS or hello for too long`(): Unit = test {
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { mute ->
            val got = async { problem { dial.line(HostAddress.of("127.0.0.1", mute.localPort)!!, host.fingerprint) } }
            clock.awaitSleeper(Dial.CONNECT_MS)
            clock.move(Dial.CONNECT_MS)
            assertEquals(Problem.NotReached, got.await())
        }
        val got = async { problem { dial.open(host.address, host.fingerprint, FakeHost.TOKEN, 1) } }
        val viewer = host.next().also { it.read() }
        clock.awaitSleeper(Dial.ANSWER_MS)
        clock.move(Dial.ANSWER_MS)
        assertEquals(Problem.NotReached, got.await())
        assertNull(viewer.read())
    }

    @Test fun `cancelling lets go at once, in the handshake and behind a stuck write`(): Unit = test {
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { mute ->
            val connecting = launch { dial.line(HostAddress.of("127.0.0.1", mute.localPort)!!, host.fingerprint) }
            mute.accept().use { s ->
                assertTrue(s.getInputStream().read() >= 0)
                connecting.cancelAndJoin()
                s.soTimeout = 5_000
                val rest = ByteArray(4096)
                while (s.getInputStream().read(rest) >= 0) Unit
            }
        }
        val (line, _) = opened() // which reads nothing from here on
        val sending = launch { while (true) line.send(Say.clipboard("a".repeat(1_000_000))) }
        Thread.sleep(300)
        assertTrue(sending.isActive)
        val since = System.nanoTime()
        sending.cancelAndJoin()
        line.close()
        assertEquals(Problem.CutOff, problem { line.receive() })
        assertTrue(System.nanoTime() - since < 2_000_000_000)
    }

    @Test fun `goodbye arrives before the end`(): Unit = test {
        val (line, viewer) = opened()
        line.send(Say.pause())
        line.bye()
        assertEquals(listOf(Say.pause(), Say.bye(), null), List(3) { viewer.read() })
    }

    @Test fun `no more than 32 MB wait`(): Unit = test {
        val (line, viewer) = opened()
        val sent = AtomicInteger()
        thread(isDaemon = true) { repeat(4) { viewer.picture(it, ByteArray(12_000_000)); sent.incrementAndGet() } }
        awaitTrue("two pictures") { sent.get() >= 2 }
        Thread.sleep(700)
        assertEquals(2, sent.get())
        repeat(4) { assertEquals(it.toLong(), (line.receive() as Picture).number) }
        line.close()
    }

    @Test fun `only what a ping was answered after counts as heard`(): Unit = test {
        val (line, viewer) = opened()
        for (message in listOf(Say.pause(), Say.key("KeyA", true), Say.key("KeyA", false)) + Say.text("a")) { line.send(message); assertEquals(message, viewer.read()) }
        viewer.say("""{"t":"ping","n":1}""")
        viewer.say("""{"t":"pong","n":99}""")
        viewer.error("busy")
        line.receive()
        assertEquals(0, line.heard.value)
        viewer.answers()
        awaitTrue("the pong") { line.heard.value == 2L }
        line.close()
    }
}
