package org.novrin.remote.model

import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.novrin.remote.core.Say
import org.novrin.remote.core.hex
import org.novrin.remote.net.FakeHost
import org.novrin.remote.net.HandClock
import org.novrin.remote.net.awaitTrue

class WakingTest {
    /** Catches every packet; nothing leaves this test. */
    private class Catcher(private val home: List<HomeNetwork>, private val fails: Boolean = false) : PacketSender {
        val caught = CopyOnWriteArrayList<Triple<String, String, Int>>()
        override fun networks() = home
        override fun send(packet: ByteArray, network: HomeNetwork, port: Int) {
            if (fails) throw IOException()
            caught += Triple(packet.hex(), network.broadcast.hostAddress!!, port)
        }
    }

    @TempDir lateinit var folder: File
    private val clock = HandClock()
    private val certificate = FakeHost.certificate()
    private val desk = FakeHost(certificate)
    private val attic = FakeHost()
    private val home = listOf(HomeNetwork(InetAddress.getByName("192.168.1.5"), InetAddress.getByName("192.168.1.255")))
    private val mac = "aa:bb:cc:dd:ee:ff"
    @AfterEach fun close() { desk.close(); attic.close() }

    private fun test(block: suspend CoroutineScope.() -> Unit): Unit = runBlocking(Dispatchers.Default) { withTimeout(30_000) { block() } }
    private fun Wake.words() = state.value.steps.associate { it.words to it.outcome }

    @Test fun `the signal goes out here and through the helper, until the computer answers`(): Unit = test {
        val all = computers(folder, clock)
        pair(all, desk); pair(all, attic, "Attic")
        desk.close()
        val catcher = Catcher(home)
        val wake = Waking(all, catcher, clock).wake(desk.fingerprint)
        val helper = attic.next()
        assertEquals("wake", helper.welcome(FakeHost.WELCOME.replace("Desk", "Attic")).getValue("for").jsonPrimitive.content)
        assertEquals(Say.wake(mac), helper.read())
        helper.say("""{"t":"woken"}""")
        assertEquals(Say.bye(), helper.read())
        val both = mapOf("This device sent the wake-up signal in its network." to WakeStep.Outcome.Done, "Attic sent the wake-up signal." to WakeStep.Outcome.Done)
        awaitTrue("both steps") { wake.words() == both }
        val packet = Json.parseToJsonElement(File(System.getProperty("novrin.fixtures"), "protocol.json").readText()).jsonObject.getValue("magic_packet").jsonObject.getValue("hex").jsonPrimitive.content
        assertEquals(listOf(Triple(packet, "192.168.1.255", 9), Triple(packet, "192.168.1.255", 7)), catcher.caught)
        FakeHost(certificate, desk.address.port).use { awake ->
            clock.awaitSleeper(Wake.PAUSE_MS)
            clock.move(Wake.PAUSE_MS)
            val viewer = awake.next()
            assertEquals("wake", viewer.welcome().getValue("for").jsonPrimitive.content)
            assertEquals(Say.bye(), viewer.read())
            assertEquals(WakeState.End.Awake, wake.state.first { it.end != null }.end)
        }
    }

    @Test fun `it says so when nothing could be sent`(): Unit = test {
        val all = computers(folder, clock)
        pair(all, desk); pair(all, attic, "Attic")
        desk.close()
        val wake = Waking(all, Catcher(emptyList()), clock).wake(desk.fingerprint)
        attic.next().let { it.welcome(FakeHost.WELCOME.replace("Desk", "Attic")); it.read(); it.error("unauthorized"); it.read() }
        awaitTrue("both steps") { wake.words().values.toList() == List(2) { WakeStep.Outcome.Failed } }
        if (wake.state.value.end == null) { clock.awaitSleeper(Wake.PAUSE_MS); clock.move(Wake.PAUSE_MS) }
        val end = wake.state.first { it.end != null }.end as WakeState.End.Failed
        assertTrue(end.words.startsWith("Nothing could be sent"), end.words)
    }

    @Test fun `it stops after 90 seconds`(): Unit = test {
        val all = computers(folder, clock)
        pair(all, desk)
        desk.close()
        val wake = Waking(all, Catcher(home), clock).wake(desk.fingerprint)
        repeat(44) { clock.awaitSleeper(Wake.PAUSE_MS); clock.move(Wake.PAUSE_MS) }
        val end = wake.state.first { it.end != null }.end as WakeState.End.Failed
        assertTrue("nobody can see whether it arrived" in end.words, end.words)
    }

    @Test fun `a helper remembers a computer when asked`(): Unit = test {
        val all = computers(folder, clock)
        pair(all, desk); pair(all, attic, "Attic")
        val remembering = async { Waking(all, Catcher(home), clock).remember(attic.fingerprint, desk.fingerprint) }
        attic.next().let { it.welcome(FakeHost.WELCOME.replace("Desk", "Attic")); assertEquals(Say.remember("Desk", mac), it.read()); it.say("""{"t":"remembered"}""") }
        assertEquals(WakeStep("Attic can wake Desk now.", WakeStep.Outcome.Done), remembering.await())
        assertEquals(1, desk.knocks.get())
    }
}
