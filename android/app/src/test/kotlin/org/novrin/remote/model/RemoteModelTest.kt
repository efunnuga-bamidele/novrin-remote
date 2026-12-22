package org.novrin.remote.model

import java.io.File
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.novrin.remote.Parts
import org.novrin.remote.core.Problem
import org.novrin.remote.net.FakeHost
import org.novrin.remote.net.HandClock
import org.novrin.remote.net.awaitTrue

class RemoteModelTest {
    /** Nothing leaves this test. */
    private val sent = AtomicInteger()
    private val catcher = object : PacketSender {
        override fun networks() = listOf(HomeNetwork(InetAddress.getByName("192.168.1.5"), InetAddress.getByName("192.168.1.255")))
        override fun send(packet: ByteArray, network: HomeNetwork, port: Int) { sent.incrementAndGet() }
    }

    @TempDir lateinit var folder: File
    private val host = FakeHost()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val clock = HandClock()
    private val model by lazy { RemoteModel(scope, { "Phone" }, clock) { Parts(computers(folder, HandClock()), catcher) } }
    private val now get() = model.state.value
    private val link get() = "novrinremote://pair?h=127.0.0.1&p=${host.address.port}&f=${host.fingerprint}&c=$CODE"
    @AfterEach fun close() { scope.cancel(); host.close() }

    @Test fun `a link knocks nowhere before a yes`(): Unit {
        model.ask(link); model.ask("https://example.org"); model.ask("$link#newer")
        awaitTrue("the list") { now.computers != null }
        Thread.sleep(300)
        assertEquals(0, host.knocks.get())
        assertEquals(host.address, now.links.first().link!!.address)
        assertEquals(2, now.links.size)
        model.yes(now.links.last())
        assertEquals(null, now.pairing, "only the question that is shown can be answered")
        val asked = now.links.first()
        model.yes(asked); model.yes(asked)
        host.next().pair(CODE)
        awaitTrue("the computer") { now.paired?.name == "Desk" && now.computers?.size == 1 }
        assertEquals(1, host.knocks.get())
        assertEquals(1, now.links.size)
        assertEquals(null, now.pairing)
    }

    @Test fun `what is typed wrong is said and asks nobody`(): Unit {
        model.pair("not an address", CODE); assertTrue("not an address" in now.pairing!!.problem!!)
        model.pair("127.0.0.1", "123"); assertEquals(Problem.WrongCode.words, now.pairing!!.problem)
        model.pairLink("novrinremote://pair?h=1"); assertTrue("not complete" in now.pairing!!.problem!!)
        model.failureIsRead(); assertEquals(null, now.pairing)
    }

    @Test fun `a failure stays until it is read, and the question with it`(): Unit {
        model.ask(link)
        model.yes(now.links.first())
        host.next().run { read(); error("code_expired"); hangUp() }
        awaitTrue("the failure") { now.pairing?.problem == Problem.CodeExpired.words }
        model.askedIsDone(now.links.single())
        assertEquals(emptyList<Asked>() to null, now.links to now.pairing)
    }

    @Test fun `waking shows its steps, stops, and goes with the computer`(): Unit {
        model.pairLink(link)
        host.next().pair(CODE)
        awaitTrue("the computer") { now.computers?.size == 1 }
        host.close()
        model.wake(host.fingerprint)
        awaitTrue("the signal") { now.wakes[host.fingerprint]?.state?.steps?.singleOrNull()?.outcome == WakeStep.Outcome.Done }
        assertEquals(2, sent.get())
        model.wake(host.fingerprint)
        model.stopWaking(host.fingerprint)
        assertTrue(now.wakes.getValue(host.fingerprint).stopped)
        assertFalse(now.wakes.getValue(host.fingerprint).isGoing)
        assertEquals(2, sent.get())
        runBlocking { model.forget(host.fingerprint) }
        awaitTrue("the empty list") { now.computers!!.isEmpty() && now.wakes.isEmpty() && now.paired == null }
    }

    @Test fun `the computers are looked at every ten seconds, and only while somebody watches`(): Unit {
        val id = host.fingerprint
        model.pairLink(link)
        host.next().pair(CODE)
        awaitTrue("the computer") { now.computers?.size == 1 }
        Thread.sleep(300)
        assertEquals(1 to emptyMap<String, Reach>(), host.knocks.get() to now.reach, "nobody watches yet")
        val watching = scope.launch { model.watch() }
        awaitTrue("the first look") { now.reach[id] == Reach(host.address) }
        assertEquals(null, host.next().readAny(), "not one message, so no session")
        clock.awaitSleeper(RemoteModel.LOOK_MS)
        assertEquals(2, host.knocks.get())
        clock.move(RemoteModel.LOOK_MS - 1); Thread.sleep(200)
        assertEquals(2, host.knocks.get())
        clock.move(1)
        awaitTrue("the second look") { host.knocks.get() == 3 }
        clock.awaitSleeper(RemoteModel.LOOK_MS)
        FakeHost().use { other ->
            assertEquals(Problem.NotAnAddress, runBlocking { try { model.changeAddress(id, "http://x"); null } catch (p: Problem) { p } })
            assertEquals(host.address, now.computers!!.single().address)
            runBlocking { model.changeAddress(id, " https://${other.address.label}/ ") }
            awaitTrue("a look at the new address at once") { now.reach[id] == Reach(other.address, Problem.OtherCertificate) }
            clock.awaitSleeper(RemoteModel.LOOK_MS)
            runBlocking { watching.cancelAndJoin() }
            val knocks = other.knocks.get()
            clock.move(3 * RemoteModel.LOOK_MS); Thread.sleep(300)
            assertEquals(knocks to 3, other.knocks.get() to host.knocks.get(), "nobody watches any more")
        }
    }
}
