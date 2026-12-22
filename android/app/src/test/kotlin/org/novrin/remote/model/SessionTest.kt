package org.novrin.remote.model

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.novrin.remote.core.FromHost
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Say
import org.novrin.remote.data.Computers
import org.novrin.remote.net.FakeHost
import org.novrin.remote.net.HandClock
import org.novrin.remote.net.awaitTrue

class SessionTest {
    @TempDir lateinit var folder: File
    private val clock = HandClock()
    private val host = FakeHost()
    private val painter = PaperPainter()
    private lateinit var all: Computers
    private lateinit var session: Session
    private val view = Say.view("1", 1600, 60, 15)
    private val everything = FakeHost.WELCOME.replace("\"control\"", "\"control\",\"clipboard\"")
    @AfterEach fun close() { if (::session.isInitialized) session.bye(); host.close() }

    private fun test(block: suspend CoroutineScope.() -> Unit): Unit = runBlocking(Dispatchers.Default) { withTimeout(30_000) { block() } }
    private suspend fun CoroutineScope.begin() { all = computers(folder, clock); pair(all, host); session = Session(all, host.fingerprint, painter, 1600, clock) }
    private suspend fun CoroutineScope.opened(welcome: String = FakeHost.WELCOME): FakeHost.Viewer {
        begin()
        return host.next().also { it.welcome(welcome); assertEquals(view, it.read()) }
    }
    private suspend fun until(what: (SessionState) -> Boolean) = session.state.first(what)
    private suspend fun marks(vararg marks: Int) = session.picture.first { (it?.surface as? Paper)?.marks == marks.toList() }!!
    private fun ended(why: FromHost.Why): (SessionState) -> Boolean = { it.phase == Phase.Ended(why.words) }
    /** What a lost line needs until the next one: [RETRY_MS][Session.RETRY_MS]. */
    private fun retry() { clock.awaitSleeper(Session.RETRY_MS); clock.move(Session.RETRY_MS) }

    @Test fun `a cut line is made again with the same view`(): Unit = test {
        val first = opened(FakeHost.WELCOME.replace("}],", "},{\"id\":\"2\",\"name\":\"Left\",\"width\":800,\"height\":600}],"))
        session.look("2", 1000, 50, 10)
        val chosen = Say.view("2", 1000, 50, 10)
        assertEquals(chosen, first.read())
        first.hangUp()
        until { it.phase == Phase.Again }
        retry()
        val second = host.next()
        second.welcome(FakeHost.WELCOME.replace("}],", "},{\"id\":\"2\",\"name\":\"Left\",\"width\":800,\"height\":600}],"))
        assertEquals(chosen, second.read())
        until { it.phase == Phase.Open }
    }

    @Test fun `it gives up a minute after the line was lost`(): Unit = test {
        val viewer = opened()
        host.close()
        viewer.hangUp()
        until { it.phase == Phase.Again }
        clock.awaitSleeper(Session.RETRY_MS)
        clock.move(Session.AGAIN_MS)
        until { it.phase == Phase.Ended(Problem.CutOff.words) }
    }

    @Test fun `no new line after a goodbye from either side`(): Unit = test {
        val viewer = opened()
        viewer.say("""{"t":"bye","why":"off"}""")
        until(ended(FromHost.Why.Off))
        assertNull(viewer.read())
        session = Session(all, host.fingerprint, painter, 1600, clock)
        val other = host.next().also { it.welcome(); it.read() }
        session.bye()
        assertEquals(Say.bye(), other.read())
        until { it.phase == Phase.Ended(null) }
        clock.move(Session.AGAIN_MS)
        Thread.sleep(100)
        assertEquals(3, host.knocks.get())
    }

    @Test fun `a removed device is marked in the list`(): Unit = test {
        opened().say("""{"t":"bye","why":"removed"}""")
        until(ended(FromHost.Why.Removed))
        assertTrue(all.list.value.single().forgotUs)
    }

    @Test fun `a first connection that fails ends at once`(): Unit = test {
        begin()
        host.next().hangUp()
        until { it.phase == Phase.Ended(Problem.NotReached.words) }
        assertEquals(2, host.knocks.get())
    }

    @Test fun `busy is a question, and only a yes takes over`(): Unit = test {
        begin()
        host.next().let { it.read(); it.error("busy") }
        until { it.phase == Phase.Busy }
        assertEquals(2, host.knocks.get())
        session.takeOver()
        assertEquals(Say.hello(FakeHost.TOKEN, 1600, takeOver = true), host.next().welcome())
        until { it.phase == Phase.Open }
    }

    @Test fun `parts are joined, and a slow screen answers for all it skipped`(): Unit = test {
        val viewer = opened()
        viewer.picture(1, jpeg(1))
        val one = marks(1)
        session.shown(one)
        assertEquals(Say.seen(1), viewer.read())
        viewer.picture(2, jpeg(2, 4, 4), w = 4, h = 4, flags = 0)
        viewer.picture(2, jpeg(3, 4, 4), x = 4, w = 4, h = 4, flags = 2)
        marks(1, 2, 3)
        viewer.picture(3, jpeg(4, 4, 4), w = 4, h = 4, flags = 2)
        val three = marks(1, 2, 3, 4)
        assertEquals(listOf(1), (one.surface as Paper).marks) // nothing newer was shown yet
        session.shown(three)
        assertEquals(listOf(Say.seen(2), Say.seen(3)), listOf(viewer.read(), viewer.read()))
        viewer.picture(4, jpeg(5))
        marks(5)
        assertEquals(4, painter.made.size) // the canvas and three, one of them used again
    }

    @Test fun `after a gap or a broken JPEG only a whole picture counts`(): Unit = test {
        val viewer = opened()
        viewer.picture(1, jpeg(1))
        session.shown(marks(1))
        assertEquals(Say.seen(1), viewer.read())
        viewer.picture(3, jpeg(3, 4, 4), w = 4, h = 4, flags = 2)
        assertEquals(listOf(view, Say.seen(3)), listOf(viewer.read(), viewer.read()))
        viewer.picture(4, jpeg(4, 4, 4), w = 4, h = 4, flags = 2)
        assertEquals(Say.seen(4), viewer.read())
        viewer.picture(5, jpeg(0))
        assertEquals(Say.seen(5), viewer.read()) // no second view within a second
        clock.awaitSleeper(Session.VIEW_MS)
        clock.move(Session.VIEW_MS)
        assertEquals(view, viewer.read())
        viewer.picture(6, jpeg(6))
        marks(6)
    }

    @Test fun `absurd sizes are never unpacked`(): Unit = test {
        val viewer = opened()
        viewer.picture(1, jpeg(1, 8193, 9), width = 8193)
        assertEquals(listOf(view, Say.seen(1)), listOf(viewer.read(), viewer.read()))
        viewer.picture(2, jpeg(1, 8192, 4609), width = 8192, height = 4609)
        assertEquals(Say.seen(2), viewer.read())
        viewer.picture(3, jpeg(1, 8000, 8000)) // the header says 16 x 9
        assertEquals(Say.seen(3), viewer.read())
        assertTrue(painter.made.isEmpty())
        viewer.picture(4, jpeg(4, 8192, 4608), width = 8192, height = 4608)
        marks(4)
    }

    @Test fun `locking hides the picture, unlocking asks for it again`(): Unit = test {
        val viewer = opened()
        session.key("KeyA", true)
        assertEquals(Say.key("KeyA", true), viewer.read())
        viewer.say("""{"t":"state","state":"locked"}""")
        assertEquals(Say.key("KeyA", false), viewer.read())
        assertFalse(until { it.locked }.mayControl)
        viewer.say("""{"t":"state","state":"open","input":false}""")
        assertEquals(view, viewer.read())
        assertEquals("This computer does not allow control yet. Allow it there in the settings.", until { !it.locked }.hint)
    }

    @Test fun `moves are joined, and leave before other input`(): Unit = test {
        val viewer = opened()
        session.move(0.1, 0.1)
        assertEquals(Say.move(0.1, 0.1), viewer.read())
        clock.awaitSleeper(Outbox.MOVE_MS)
        session.move(0.2, 0.2)
        session.move(0.3, 0.3)
        session.scroll(0.0, -0.6)
        session.scroll(0.0, -0.6)
        assertEquals(listOf(Say.move(0.3, 0.3), Say.scroll(0.0, -1.0)), listOf(viewer.read(), viewer.read()))
        session.move(0.4, 0.4)
        session.move(0.5, 0.5)
        session.shown(ScreenPicture(Paper(1, 1), 0)) // goes through the same thread, so the moves are in
        clock.move(Outbox.MOVE_MS)
        assertEquals(Say.move(0.5, 0.5), viewer.read())
        session.text("a".repeat(1001))
        assertEquals(Say.text("a".repeat(1001)), listOf(viewer.read(), viewer.read()))
    }

    @Test fun `a pause lets go, stops the pictures and answers at once`(): Unit = test {
        val viewer = opened()
        viewer.picture(1, jpeg(1))
        marks(1)
        session.button(MouseButton.Left, true, 0.5, 0.5)
        session.key("ShiftLeft", true)
        session.pause()
        assertEquals(
            listOf(Say.button(MouseButton.Left, true, 0.5, 0.5), Say.key("ShiftLeft", true), Say.button(MouseButton.Left, false, 0.5, 0.5), Say.key("ShiftLeft", false), Say.seen(1), Say.pause()),
            List(6) { viewer.read() },
        )
        viewer.picture(2, jpeg(2))
        assertEquals(Say.seen(2), viewer.read())
        session.key("KeyA", true)
        session.resume()
        assertEquals(view, viewer.read())
        session.key("KeyB", true)
        session.focusLost()
        assertEquals(listOf(Say.key("KeyB", true), Say.key("KeyB", false)), listOf(viewer.read(), viewer.read()))
        session.key("KeyC", true)
        viewer.say("""{"t":"rights","rights":["see"]}""")
        assertEquals(listOf(Say.key("KeyC", true), Say.key("KeyC", false)), listOf(viewer.read(), viewer.read()))
    }

    @Test fun `the clipboard goes both ways, only with the right`(): Unit = test {
        val viewer = opened(everything)
        session.sendClipboard("héllo")
        session.getClipboard()
        assertEquals(listOf(Say.clipboard("héllo"), Say.getClipboard()), listOf(viewer.read(), viewer.read()))
        viewer.say("""{"t":"clipboard","text":"asked"}""")
        assertEquals("asked" to true, session.clipboard.first().let { it.text to it.asked })
        viewer.say("""{"t":"clipboard","text":"unasked"}""")
        assertEquals("unasked" to false, session.clipboard.first().let { it.text to it.asked })
        session.sendClipboard("a".repeat(1024 * 1024))
        until { it.notice == Problem.TooLong.words }
        viewer.say("""{"t":"rights","rights":["see","control"]}""")
        viewer.say("""{"t":"clipboard","text":"no right"}""")
        until { !it.mayUseClipboard }
        session.sendClipboard("no")
        session.key("KeyA", true)
        assertEquals(Say.key("KeyA", true), viewer.read())
        viewer.say(FakeHost.WELCOME.replace("welcome", "rights").replace("\"control\"", "\"clipboard\""))
        viewer.say("""{"t":"clipboard","text":"with the right"}""")
        assertEquals("with the right", session.clipboard.first().text)
    }
}
