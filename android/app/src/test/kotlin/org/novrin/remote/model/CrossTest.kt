package org.novrin.remote.model

import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.PairLink
import org.novrin.remote.core.Picture
import org.novrin.remote.data.Computer
import org.novrin.remote.data.Computers
import org.novrin.remote.data.SoftKeys

/** Against the programs of the other systems on 127.0.0.1, started by cross/run.sh. */
class CrossTest {
    @TempDir lateinit var folder: File
    private val keys = mutableMapOf<String, SoftKeys>()
    private val all by lazy { Computers(folder) { synchronized(keys) { keys.getOrPut(it) { SoftKeys() } } } }

    /** Really unpacks each part. Android's own classes hide the reader of this Java, so it is asked for by name. */
    private class Canvas(override val width: Int, override val height: Int) : Surface {
        @Volatile var dot = 0
        override fun copy(from: Surface) { dot = (from as Canvas).dot }
        override fun draw(part: Picture): Boolean {
            val at = part.frame.indices.first { part.frame[it] == 0xff.toByte() && part.frame[it + 1] == 0xd8.toByte() }
            val image = Class.forName("javax.imageio.ImageIO").getMethod("read", InputStream::class.java)
                .invoke(null, ByteArrayInputStream(part.frame, at, part.frame.size - at)) ?: return false
            val int = Int::class.javaPrimitiveType
            dot = image.javaClass.getMethod("getRGB", int, int).invoke(image, 2, 2) as Int
            return true
        }
    }
    private fun test(name: String, block: suspend CoroutineScope.(PairLink) -> Unit) {
        val link = System.getenv(name)
        assumeTrue(link != null)
        runBlocking(Dispatchers.Default) { withTimeout(30_000) { block(PairLink.parse(link)!!) } }
    }
    private suspend fun pair(link: PairLink): Computer = all.pair(link.address, link.code, "Phone", link.fingerprint)

    @Test fun `sees and controls a computer`(): Unit = test("NOVRIN_CROSS_HOST") { link ->
        val computer = pair(link)
        assertTrue(computer.system in listOf(HostSystem.Windows, HostSystem.Mac), computer.toString())
        val session = Session(all, computer.id, ::Canvas, 800)
        try {
            val state = session.state.first { it.phase == Phase.Open && it.mayUseClipboard }
            assertTrue(state.mayControl)
            val picture = session.picture.first { it != null }!!
            session.shown(picture)
            assertEquals(800, picture.surface.width)
            println("picture ${picture.surface.width} x ${picture.surface.height}, a dot of it: ${Integer.toHexString((picture.surface as Canvas).dot)}")
            session.move(0.25, 0.75)
            session.button(MouseButton.Left, true, 0.25, 0.75)
            session.button(MouseButton.Left, false, 0.25, 0.75)
            session.scroll(0.0, -3.0)
            session.key("KeyA", true)
            session.key("KeyA", false)
            session.text("héllo 👋")
            session.sendClipboard("from the phone")
            delay(200)
            session.getClipboard()
            val clip = session.clipboard.first()
            assertTrue(clip.asked && clip.text.startsWith("from the phone"), clip.text)
            session.key("ShiftLeft", true)
            delay(300)
        } finally { session.bye() }
        session.state.first { it.phase is Phase.Ended }
    }
    @Test fun `pairs with the waker`(): Unit = test("NOVRIN_CROSS_WAKER") { assertEquals(HostSystem.Waker, pair(it).system) }
}
