package org.novrin.remote.core

import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class PairingTest {
    private val sample = Json.parseToJsonElement(File(System.getProperty("novrin.fixtures")!!, "protocol.json").readText()).jsonObject
    private fun s(key: String) = sample.getValue(key).jsonPrimitive.content
    private val f = s("fingerprint")
    private val c = s("code")

    @Test fun `the shared sample comes out exactly`(): Unit {
        assertEquals(c, PairingCode.normalise(s("typed_code")))
        assertEquals(s("name"), Proof.cleanName(s("name")))
        assertEquals(s("viewer_proof"), Proof.viewer(c, f, s("name")))
        assertTrue(Proof.hostIsRight(s("host_proof"), c, f, s("token")))
        val link = PairLink.parse(s("link"))!!
        assertEquals(HostAddress.of("10.66.0.2", 8687), link.address)
        assertEquals(f to c, link.fingerprint to link.code)
    }

    @Test fun `a wrong proof of the host is refused`(): Unit {
        for (bad in listOf("", s("viewer_proof"), s("host_proof").dropLast(1), s("host_proof") + "0")) assertFalse(Proof.hostIsRight(bad, c, f, s("token")), bad)
        assertFalse(Proof.hostIsRight(s("host_proof"), "0000000000", f, s("token")))
        assertFalse(Proof.hostIsRight(s("host_proof"), c, "a".repeat(64), s("token")))
        assertFalse(Proof.hostIsRight(s("host_proof"), c, f, s("token") + "x"))
    }

    @Test fun codes(): Unit {
        for ((typed, code) in listOf("oil00-oil00" to "0110001100", " 7K3QM – X9T2B\n" to c, "7k3qmx9t2" to null, "7k3qmx9t2bb" to null, "7k3qm-x9t2u" to null, "7k3q-mx9t-2bcd-efgh" to "7K3QMX9T2BCDEFGH", "7k3q-mx9t-2bcd" to null, "" to null))
            assertEquals(code, PairingCode.normalise(typed), typed)
    }

    @Test fun `links that are not ours or not whole`(): Unit {
        val good = s("link")
        for (bad in listOf(good.replace("novrinremote", "novrinhome"), good.replace("//pair", "//other"), good.replace("p=8687", "p=0"), good.replace("&f=8d", "&f="), good.substringBefore("&c="), "$good&c=$c", "$good#x"))
            assertNull(PairLink.parse(bad), bad)
    }

    @Test fun `typed addresses`(): Unit {
        assertEquals(HostAddress.of("10.66.0.2", 8687), HostAddress.typed(" 10.66.0.2 "))
        assertEquals(HostAddress.of("fd00::1", 9000), HostAddress.typed("[fd00::1]:9000"))
        for (bad in listOf("", "2130706433", "a b", "10.0.0.1:99999")) assertNull(HostAddress.typed(bad), bad)
    }
}
