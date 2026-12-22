package org.novrin.remote.model

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.getAndUpdate
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.novrin.remote.Parts
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.PairLink
import org.novrin.remote.core.PairingCode
import org.novrin.remote.core.Problem
import org.novrin.remote.data.Computer
import org.novrin.remote.net.Clock

/** Somebody opened or scanned something. [link] is null when it is no whole pairing link. */
class Asked(val link: PairLink?)

/** One try to pair with the computer at [label]; without a [problem] it goes on. */
data class Pairing(val label: String, val fromLink: Boolean, val problem: String? = null) { val isGoing get() = problem == null }

/** One try to wake a computer, as far as it has come. */
data class Waked(val state: WakeState = WakeState(emptyList()), val stopped: Boolean = false) { val isGoing get() = state.end == null && !stopped }

/** What the last look at [address] found: the computer itself, or the [problem]. */
data class Reach(val address: HostAddress, val problem: Problem? = null)

data class RemoteState(
    /** Null until they are read. */
    val computers: List<Computer>? = null,
    val trouble: String? = null,
    /** To be asked about, one after the other. */
    val links: List<Asked> = emptyList(),
    val pairing: Pairing? = null,
    /** Just paired, until people have read it. */
    val paired: Computer? = null,
    val wakes: Map<String, Waked> = emptyMap(),
    /** Only of the computers that were looked at since the list came on the screen. */
    val reach: Map<String, Reach> = emptyMap(),
)

/** What the screens show and ask for. It works in [scope], the app's own, so that pairing and waking go on without a screen. */
class RemoteModel(private val scope: CoroutineScope, private val deviceName: () -> String, private val clock: Clock = Clock.System, parts: suspend () -> Parts) {
    companion object { const val LOOK_MS = 10_000L }

    private val parts = scope.async { parts() }
    private val now = MutableStateFlow(RemoteState())
    val state: StateFlow<RemoteState> = now.asStateFlow()
    private val waking = ConcurrentHashMap<String, Job>()

    init {
        scope.launch {
            val all = this@RemoteModel.parts.await().computers
            now.update { it.copy(trouble = all.trouble) }
            all.list.collect { list -> now.update { it.copy(computers = list) } }
        }
    }

    fun troubleIsRead() = now.update { it.copy(trouble = null) }
    fun pairedIsRead() = now.update { it.copy(paired = null) }
    fun failureIsRead() = now.update { if (it.pairing?.isGoing == false) it.copy(pairing = null) else it }

    /** Only remembers the link: any web page can send one. The question that is shown stays; of those that wait, the newest. */
    fun ask(link: String) = now.update { it.copy(links = it.links.take(1) + Asked(PairLink.parse(link))) }

    /** The answer is no, or there was nothing to ask. */
    fun askedIsDone(asked: Asked) = now.update { it.copy(links = it.links - asked, pairing = it.pairing?.takeIf { p -> p.isGoing || !p.fromLink }) }

    /** The answer is yes, to the question that is shown. */
    fun yes(asked: Asked) { if (now.value.links.firstOrNull() === asked) asked.link?.let { pair(it, asked) } }

    /** What people typed, address and code or a link; they pressed Pair. */
    fun pair(address: String, code: String) {
        val at = HostAddress.typed(address)
        val right = PairingCode.normalise(code)
        when {
            at == null -> begin(Pairing(address.trim(), false, Problem.NotAnAddress.words))
            right == null -> begin(Pairing(at.label, false, Problem.WrongCode.words))
            else -> pair(at, right, null, null)
        }
    }

    fun pairLink(typed: String) {
        PairLink.parse(typed)?.let { pair(it, null) } ?: begin(Pairing("the link", false, "This pairing link is not complete. Copy the whole link from the other computer, or type its address and the code."))
    }

    private fun pair(link: PairLink, asked: Asked?) = pair(link.address, link.code, link.fingerprint, asked)

    /** False while another pairing goes on. */
    private fun begin(pairing: Pairing) = now.getAndUpdate { if (it.pairing?.isGoing == true) it else it.copy(pairing = pairing, paired = null) }.pairing?.isGoing != true

    private fun pair(address: HostAddress, code: String, fingerprint: String?, asked: Asked?) {
        val going = Pairing(address.label, asked != null)
        if (begin(going)) scope.launch {
            try {
                val computer = parts.await().computers.pair(address, code, deviceName(), fingerprint)
                now.update { it.copy(links = it.links.filter { a -> a !== asked }, pairing = null, paired = computer) }
            } catch (p: Problem) {
                now.update { it.copy(pairing = going.copy(problem = p.words)) }
            }
        }
    }

    suspend fun rename(id: String, name: String) = parts.await().computers.rename(id, name)

    /** For the same computer; [typed] follows the rules of pairing. */
    suspend fun changeAddress(id: String, typed: String) = parts.await().computers.changeAddress(id, HostAddress.typed(typed) ?: throw Problem.NotAnAddress)

    /**
     * Looks every [LOOK_MS] whether the computers answer, until it is cancelled: only for as long as the list is on the
     * screen. A new computer or address is looked at at once; one that forgot this device is not looked at.
     */
    suspend fun watch() {
        // What was seen before people looked away says nothing about now
        now.update { it.copy(reach = emptyMap()) }
        val all = parts.await().computers
        all.list.map { list -> list.filter { !it.forgotUs }.map { it.id to it.address } }.distinctUntilChanged().collectLatest { places ->
            while (places.isNotEmpty()) {
                coroutineScope {
                    for ((id, address) in places) launch {
                        val found = Reach(address, all.look(id))
                        now.update { if (isActive) it.copy(reach = it.reach + (id to found)) else it }
                    }
                }
                clock.sleep(LOOK_MS)
            }
        }
    }

    suspend fun forget(id: String) {
        closeWake(id)
        parts.await().computers.forget(id)
        now.update { it.copy(paired = it.paired?.takeIf { c -> c.id != id }) }
    }

    suspend fun remember(helper: String, id: String): WakeStep = parts.await().waking.remember(helper, id)

    fun wake(id: String) {
        if (now.getAndUpdate { if (it.wakes[id]?.isGoing == true) it else it.copy(wakes = it.wakes + (id to Waked())) }.wakes[id]?.isGoing == true) return
        waking[id] = scope.launch {
            val wake = parts.await().waking.wake(id)
            try {
                wake.state.first { s -> now.update { if (isActive) it.changed(id) { w -> w.copy(state = s) } else it }; s.end != null }
            } finally { wake.stop() }
        }
    }

    fun stopWaking(id: String) {
        waking.remove(id)?.cancel()
        now.update { it.changed(id) { w -> if (w.isGoing) w.copy(stopped = true) else w } }
    }

    fun closeWake(id: String) { stopWaking(id); now.update { it.copy(wakes = it.wakes - id) } }

    private fun RemoteState.changed(id: String, how: (Waked) -> Waked) = wakes[id]?.let { copy(wakes = wakes + (id to how(it))) } ?: this
}
