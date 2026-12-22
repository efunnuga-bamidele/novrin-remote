package org.novrin.remote.data

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.Problem
import org.novrin.remote.net.Dial
import org.novrin.remote.net.FakeHost
import org.novrin.remote.net.HandClock

class ComputersTest {
    @TempDir lateinit var folder: File
    private val code = "7K3QMX9T2B"
    private val keys = mutableMapOf<String, SoftKeys>()
    private val host = FakeHost()
    private val id = host.fingerprint
    private fun computers() = Computers(folder, Dial(HandClock())) { keys.getOrPut(it) { SoftKeys() } }
    private fun files() = folder.list()!!.toSet()
    @AfterEach fun close(): Unit = host.close()

    private fun test(block: suspend CoroutineScope.() -> Unit): Unit = runBlocking(Dispatchers.Default) { withTimeout(20_000) { block() } }
    private suspend fun problem(block: suspend () -> Unit): Problem? = try { block(); null } catch (p: Problem) { p }
    private suspend fun CoroutineScope.paired(all: Computers, token: String = FakeHost.TOKEN): Computer {
        val pairing = async { all.pair(host.address, code, "My\nphone", id) }
        assertEquals("My phone", host.next().pair(code, token).getValue("name").jsonPrimitive.content)
        return pairing.await()
    }

    @Test fun `pairing keeps the computer and its sealed token, also for the next start`(): Unit = test {
        val all = computers()
        val c = paired(all)
        assertEquals(Computer(id, "Desk", null, host.address, HostSystem.Linux, listOf("aa:bb:cc:dd:ee:ff")), c)
        assertEquals(setOf("computers.json", "$id.token"), files())
        assertFalse(folder.listFiles()!!.any { FakeHost.TOKEN in it.readText(Charsets.ISO_8859_1) })
        val later = computers()
        assertEquals(listOf(c), later.list.value)
        val opening = async { later.open(id, 2560) }
        assertEquals(FakeHost.TOKEN, host.next().welcome(FakeHost.WELCOME.replace("Desk", "New desk")).getValue("token").jsonPrimitive.content)
        opening.await().line.close()
        assertEquals("New desk", later.list.value.single().name)
    }

    @Test fun `pairing by a typed address uses the certificate that answers`(): Unit = test {
        val all = computers()
        val pairing = async { all.pair(host.address, code, "Phone") }
        assertEquals("Phone", generateSequence { host.next() }.firstNotNullOf { v -> v.takeIf { host.knocks.get() == 2 } }.pair(code).getValue("name").jsonPrimitive.content)
        assertEquals(id, pairing.await().id)
    }

    @Test fun `without the host's proof nothing is kept`(): Unit = test {
        val all = computers()
        for (proof in listOf("", "ab".repeat(32))) {
            val got = async { problem { all.pair(host.address, code, "Phone", id) } }
            host.next().pair(code, proof = proof)
            assertEquals(Problem.WrongProof, got.await())
            assertEquals(emptySet<String>() to emptyList<Computer>(), files() to all.list.value)
            assertTrue(keys.values.all { it.get() == null })
        }
    }

    @Test fun `a wrong code, and another certificate than the link's`(): Unit = test {
        val all = computers()
        val got = async { problem { all.pair(host.address, "0000000000", "Phone", id) } }
        host.next().pair(code)
        assertEquals(Problem.WrongCode, got.await())
        assertEquals(Problem.OtherCertificate, problem { all.pair(host.address, code, "Phone", "ab".repeat(32)) })
        assertEquals(emptySet<String>(), files())
    }

    @Test fun `a Keystore that fails for a moment costs no token when pairing again`(): Unit = test {
        val all = computers()
        paired(all)
        keys.values.single().fails = true
        val again = async { problem { all.pair(host.address, code, "Phone", id) } }
        host.next().pair(code)
        assertEquals(Problem.Keystore, again.await())
        keys.values.single().fails = false
        val opening = async { computers().open(id, 2560) }
        assertEquals(FakeHost.TOKEN, host.next().welcome().getValue("token").jsonPrimitive.content)
        opening.await().line.close()
    }

    @Test fun `another certificate at a known address changes nothing`(): Unit = test {
        val all = computers()
        val c = paired(all)
        host.close()
        FakeHost(port = host.address.port).use { assertEquals(Problem.OtherCertificate, problem { all.open(id, 1).line.close() }) }
        assertEquals(listOf(c), all.list.value)
        assertTrue("$id.token" in files())
    }

    @Test fun `a look says nothing to the computer and tells what answers`(): Unit = test {
        val all = computers()
        val c = paired(all)
        assertEquals(null, all.look(id))
        assertEquals(null, host.next().readAny(), "not one message")
        host.close()
        assertEquals(Problem.NotReached, all.look(id))
        FakeHost(port = host.address.port).use { assertEquals(Problem.OtherCertificate, all.look(id)) }
        assertEquals(listOf(c), all.list.value)
        assertTrue("$id.token" in files())
    }

    @Test fun `a new address keeps the certificate, the token and the name, and refuses another computer`(): Unit = test {
        val certificate = FakeHost.certificate()
        val before = FakeHost(certificate)
        val all = computers()
        val pairing = async { all.pair(before.address, code, "Phone", before.fingerprint) }
        before.next().pair(code)
        val c = pairing.await()
        all.rename(c.id, "Study")
        before.close()
        all.changeAddress(c.id, host.address)
        assertEquals(Problem.OtherCertificate, problem { all.open(c.id, 1).line.close() })
        FakeHost(certificate).use { moved ->
            all.changeAddress(c.id, moved.address)
            val later = computers()
            assertEquals(listOf(c.copy(ownName = "Study", address = moved.address)), later.list.value)
            val opening = async { later.open(c.id, 1) }
            assertEquals(FakeHost.TOKEN, moved.next().welcome().getValue("token").jsonPrimitive.content)
            opening.await().line.close()
        }
        File(folder, "computers.json").delete(); File(folder, "computers.json/in the way").mkdirs()
        assertEquals(Problem.NotSaved, problem { all.changeAddress(c.id, host.address) })
    }

    @Test fun `a computer that forgot this device stays in the list until it is paired again`(): Unit = test {
        val all = computers()
        paired(all)
        all.rename(id, " Study ")
        val got = async { problem { all.open(id, 1).line.close() } }
        host.next().run { read(); error("unauthorized"); hangUp() }
        assertEquals(Problem.Unauthorized, got.await())
        assertTrue(computers().list.value.single().forgotUs)
        assertFalse("$id.token" in files())
        assertEquals(Problem.Unauthorized, problem { all.open(id, 1).line.close() })
        assertEquals(1, host.knocks.get() - 1) // the last one did not even knock
        val again = paired(all, FakeHost.TOKEN.reversed())
        assertEquals("Study" to false, again.name to again.forgotUs)
        assertEquals(listOf(again), all.list.value)
        all.rename(id, " ")
        assertEquals("Desk", computers().list.value.single().name)
    }

    @Test fun `forgetting leaves nothing, and neither does a crash`(): Unit = test {
        val all = computers()
        paired(all)
        all.forget(id)
        assertEquals(emptyList<Computer>(), all.list.value)
        assertEquals(setOf("computers.json"), files())
        assertTrue(keys.values.all { it.get() == null })
        paired(all)
        File(folder, "computers.json").delete()
        assertEquals(emptyList<Computer>(), computers().list.value)
        assertEquals(emptySet<String>(), files())
    }

    /** What a computer has here that is in no list. */
    private fun token(id: String): SoftKeys {
        File(folder, "$id.token").writeText("sealed")
        return keys.getOrPut("novrin-remote-$id") { SoftKeys() }.also { it.getOrCreate() }
    }

    @Test fun `a damaged list is kept with its tokens until a computer is paired`(): Unit = test {
        paired(computers())
        val other = "ab".repeat(32)
        val key = token(other)
        val text = File(folder, "computers.json").readText().dropLast(1)
        File(folder, "computers.json").writeText(text)
        assertTrue("damaged" in computers().trouble!!)
        val all = computers() // and the start after that
        assertEquals(setOf("computers.damaged.json", "$id.token", "$other.token"), files())
        assertEquals(text, File(folder, "computers.damaged.json").readText())
        assertTrue(key.get() != null && keys.getValue("novrin-remote-$id").get() != null)
        paired(all)
        assertEquals(setOf("computers.json", "$id.token"), files())
        assertEquals(null, key.get())
    }

    @Test fun `an entry that cannot be read is told once and kept with its token until a computer is forgotten`(): Unit = test {
        val c = paired(computers())
        val other = "ab".repeat(32)
        val key = token(other)
        val text = File(folder, "computers.json").readText().replace("[{", """[{"id":"$other","host_name":"Attic"},{""")
        File(folder, "computers.json").writeText(text)
        val all = computers()
        assertEquals(listOf(c), all.list.value)
        assertTrue("damaged" in all.trouble.orEmpty())
        val later = computers()
        assertEquals(null, later.trouble)
        later.rename(id, "Study")
        assertEquals(text, File(folder, "computers.damaged.json").readText())
        assertEquals(setOf("computers.json", "computers.damaged.json", "$id.token", "$other.token"), files())
        assertTrue(key.get() != null)
        later.forget(id)
        assertEquals(setOf("computers.json"), files())
        assertEquals(null, key.get())
    }

    @Test fun `a list that cannot be saved or read`(): Unit = test {
        File(folder, "computers.json").writeText("""{"computers":[{"id":"../../x","host":"10.0.0.1","port":8687}]}""")
        assertEquals(emptyList<Computer>(), computers().list.value)
        File(folder, "computers.json").writeText("{")
        val all = computers()
        assertTrue("damaged" in all.trouble!!)
        assertEquals(setOf("computers.damaged.json"), files())
        File(folder, "computers.json/in the way").mkdirs()
        val got = async { problem { all.pair(host.address, code, "Phone", id) } }
        host.next().pair(code)
        assertEquals(Problem.NotSaved, got.await())
        assertFalse("$id.token" in files())
    }
}
