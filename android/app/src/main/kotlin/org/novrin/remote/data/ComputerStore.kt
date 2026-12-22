package org.novrin.remote.data

import java.io.File
import java.io.IOException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.Problem
import org.novrin.remote.core.each
import org.novrin.remote.core.flag
import org.novrin.remote.core.macs
import org.novrin.remote.core.parseObject
import org.novrin.remote.core.text
import org.novrin.remote.core.whole

/**
 * A computer this device is paired with. [id] is the fingerprint of its certificate, never something the computer
 * chose: it is also a file name. Its token is not here but in a [SealedFile] of its own.
 */
data class Computer(
    val id: String, val hostName: String?, val ownName: String?, val address: HostAddress, val system: HostSystem, val mac: List<String>,
    /** The computer does not know this device any more: only pairing again helps. */
    val forgotUs: Boolean = false,
) {
    val name get() = ownName ?: hostName ?: address.label
}

/** In [folder]: `computers.json`, and for each computer `<id>.token`, sealed with a key of its own. [Computers] holds the lock around the calls. */
internal class ComputerStore(private val folder: File, private val keys: (alias: String) -> KeySource) {
    private val list = File(folder, "computers.json")
    private fun tokenFile(id: String) = File(folder, "$id.token")
    private fun sealed(id: String) = SealedFile(tokenFile(id), keys("novrin-remote-$id"), 1)

    var computers: List<Computer> = emptyList()
        private set
    var trouble: String? = null
        private set
    /** Not after a list that is there but cannot be read: saving would lose it. */
    private var maySave = true

    init {
        try {
            if (list.exists()) computers = parse(list.readText())
        } catch (_: Problem) {
            maySave = list.renameTo(File(folder, "computers.damaged.json"))
            trouble = "The list of computers was damaged. Pair again."
        } catch (_: IOException) {
            maySave = false
            trouble = "The list of computers could not be read."
        }
        // What a crash in the middle of pairing or forgetting left behind.
        if (maySave) for (name in folder.list().orEmpty()) {
            val id = name.removeSuffix(".token")
            if (id != name && computers.none { it.id == id }) sealed(id).remove()
        }
    }

    private fun parse(text: String): List<Computer> {
        val o = parseObject(text)
        if (o["computers"] !is JsonArray) throw Problem.BadAnswer
        return o.each("computers") { c ->
            val address = HostAddress.of(c.text("host") ?: return@each null, c.whole("port")?.toInt() ?: return@each null) ?: return@each null
            val id = c.text("id")?.takeIf { ID.matches(it) } ?: return@each null
            Computer(id, c.text("host_name"), c.text("own_name"), address, HostSystem.of(c.text("system")), macs(c), c.flag("forgot_us") == true)
        }.distinctBy { it.id }
    }

    /** False when it could not be written; then nothing has changed. */
    fun save(all: List<Computer>): Boolean {
        if (!maySave) return false
        val entries = all.map { c ->
            JsonObject(mapOf(
                "id" to JsonPrimitive(c.id), "host_name" to JsonPrimitive(c.hostName), "own_name" to JsonPrimitive(c.ownName), "host" to JsonPrimitive(c.address.host), "port" to JsonPrimitive(c.address.port),
                "system" to JsonPrimitive(c.system.id), "mac" to JsonArray(c.mac.map(::JsonPrimitive)), "forgot_us" to JsonPrimitive(c.forgotUs),
            ))
        }
        try { writeAtomically(list, JsonObject(mapOf("computers" to JsonArray(entries))).toString().toByteArray()) } catch (_: IOException) { return false }
        computers = all
        return true
    }

    /** Adds a computer, or replaces the one with the same id in its place. When it throws, everything is as before. */
    fun keep(computer: Computer, token: String) {
        val file = sealed(computer.id)
        val before = file.open()
        if (!file.seal(token.toByteArray())) {
            if (before == null) file.remove()
            throw Problem.Keystore
        }
        val known = computers.any { it.id == computer.id }
        if (save(if (known) computers.map { if (it.id == computer.id) computer else it } else computers + computer)) return
        if (before == null) file.remove() else file.seal(before)
        throw Problem.NotSaved
    }

    /** Null when there is none, or none that can ever be opened again. */
    fun token(id: String): String? = when (val found = sealed(id).read()) {
        is SealedFile.Opened.Bytes -> String(found.bytes)
        SealedFile.Opened.Missing -> null
        SealedFile.Opened.Unreadable -> throw Problem.Keystore
    }

    fun removeToken(id: String): Boolean { sealed(id).remove(); return !tokenFile(id).exists() }

    private companion object { val ID = Regex("[0-9a-f]{64}") }
}
