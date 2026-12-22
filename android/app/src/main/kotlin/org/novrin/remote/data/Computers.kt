package org.novrin.remote.data

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Proof
import org.novrin.remote.core.oneLine
import org.novrin.remote.net.Dial
import org.novrin.remote.net.Opened

/**
 * The computers this device is paired with: pairing, connecting, and the [list]. Make one for the whole app, off the
 * main thread because it reads files, with a [folder] that is never backed up. What goes wrong is a [Problem].
 */
class Computers(folder: File, private val dial: Dial = Dial(), keys: (alias: String) -> KeySource = ::AndroidKeystoreKey) {
    private val store = ComputerStore(folder, keys)
    private val lock = Mutex()
    private val shown = MutableStateFlow(store.computers)

    val list: StateFlow<List<Computer>> = shown.asStateFlow()
    /** Something about the files that people should know. */
    val trouble: String? get() = store.trouble

    /** Never half done: a cancelled caller does not stop it. */
    private suspend fun <T> stored(block: ComputerStore.() -> T): T = withContext(NonCancellable + Dispatchers.IO) {
        lock.withLock { try { store.block() } finally { shown.value = store.computers } }
    }

    /**
     * Pairs with the [code] (as [org.novrin.remote.core.PairingCode] gives it) that the computer shows. [fingerprint] is
     * the one of a link; without it, whatever certificate answers there has to prove that its host knows the code.
     */
    suspend fun pair(address: HostAddress, code: String, deviceName: String, fingerprint: String? = null): Computer {
        val seen = fingerprint ?: dial.fingerprint(address)
        val name = Proof.cleanName(deviceName)
        val paired = dial.pair(address, seen, name, Proof.viewer(code, seen, name))
        if (!Proof.hostIsRight(paired.proof, code, seen, paired.token)) throw Problem.WrongProof
        return stored {
            val ownName = computers.find { it.id == seen }?.ownName
            Computer(seen, paired.hostName, ownName, address, paired.system, paired.mac).also { keep(it, paired.token) }
        }
    }

    /**
     * Connects to a computer of the list; the caller closes the line. [Problem.Unauthorized]: it has forgotten this
     * device, which the list then says too. [Problem.Busy]: ask, then again with [takeOver].
     */
    suspend fun open(id: String, maxSide: Int, takeOver: Boolean = false, forWake: Boolean = false): Opened {
        val computer = list.value.find { it.id == id } ?: throw Problem.Unauthorized
        val token = stored { token(id) } ?: run { forgotUs(id); throw Problem.Unauthorized }
        val opened = try {
            dial.open(computer.address, id, token, maxSide, takeOver, forWake)
        } catch (p: Problem.Unauthorized) {
            forgotUs(id, token)
            throw p
        }
        try {
            val w = opened.welcome
            // Not worth a word when it cannot be saved: it comes again with the next welcome.
            stored { change(id) { it.copy(hostName = w.hostName ?: it.hostName, system = w.system, mac = w.mac.ifEmpty { it.mac }) } }
        } catch (t: Throwable) {
            opened.line.close()
            throw t
        }
        return opened
    }

    /** Why the computer does not answer with its own certificate now; null when it does. Nothing is said to it, so no session begins and its sign stays away. */
    suspend fun look(id: String): Problem? = try {
        dial.line((list.value.find { it.id == id } ?: throw Problem.NotReached).address, id).close()
        null
    } catch (p: Problem) { p }

    /** Does nothing when [token] is no longer the one in use. */
    private suspend fun forgotUs(id: String, token: String? = null): Unit = stored {
        if (token == null || token(id) == token) {
            removeToken(id)
            change(id) { it.copy(forgotUs = true) }
        }
    }

    /** For a session that ended with [org.novrin.remote.core.FromHost.Why.Removed]. */
    suspend fun wasRemoved(id: String) = forgotUs(id)

    /** Nothing in [name]: the computer's own name again. */
    suspend fun rename(id: String, name: String) {
        if (!stored { change(id) { it.copy(ownName = oneLine(name)) } }) throw Problem.NotSaved
    }

    /** The same computer under a new address: whatever else answers there is refused, because [id] is the certificate. */
    suspend fun changeAddress(id: String, address: HostAddress) {
        if (!stored { change(id) { it.copy(address = address) } }) throw Problem.NotSaved
    }

    /** The token goes first, whatever happens to the rest. Close a line to this computer before. */
    suspend fun forget(id: String) {
        if (!stored { val gone = removeToken(id); save(computers.filter { it.id != id }) && gone }) throw Problem.NotSaved
    }

    private fun ComputerStore.change(id: String, how: (Computer) -> Computer): Boolean {
        val changed = computers.map { if (it.id == id) how(it) else it }
        return changed == computers || save(changed)
    }
}
