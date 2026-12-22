package org.novrin.remote.model

import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import org.novrin.remote.core.FromHost
import org.novrin.remote.core.MagicPacket
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Say
import org.novrin.remote.data.Computer
import org.novrin.remote.data.Computers
import org.novrin.remote.net.Clock
import org.novrin.remote.net.Opened
import org.novrin.remote.net.within

/** A private network that this device is in: its own address there, and the one that reaches everybody. */
data class HomeNetwork(val own: InetAddress, val broadcast: InetAddress)

/** Sends packets to whole networks: [UdpSender] on the phone. May block and may throw [IOException]. */
interface PacketSender {
    fun networks(): List<HomeNetwork>
    fun send(packet: ByteArray, network: HomeNetwork, port: Int)
}

object UdpSender : PacketSender {
    /** Without VPNs, which carry no broadcasts, and without the mobile network. */
    override fun networks(): List<HomeNetwork> = NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
        .filter { it.isUp && !it.isLoopback && !it.isPointToPoint }
        .flatMap { it.interfaceAddresses }
        .mapNotNull { a -> a.broadcast?.takeIf { a.address.isSiteLocalAddress || a.address.isLinkLocalAddress }?.let { HomeNetwork(a.address, it) } }

    override fun send(packet: ByteArray, network: HomeNetwork, port: Int) = DatagramSocket(InetSocketAddress(network.own, 0)).use {
        it.broadcast = true
        it.send(DatagramPacket(packet, packet.size, network.broadcast, port))
    }
}

/** One thing that is done to wake a computer, in words for people. */
data class WakeStep(val words: String, val outcome: Outcome) {
    enum class Outcome { Doing, Done, Failed }
}

/** [end] is null while it goes on. */
data class WakeState(val steps: List<WakeStep>, val end: End? = null) {
    sealed interface End {
        /** The computer answers: a [Session] can begin. */
        data object Awake : End
        data class Failed(val words: String) : End
    }
}

/** Wakes computers of the list, and lets helpers remember them. */
class Waking(private val computers: Computers, private val sender: PacketSender, private val clock: Clock = Clock.System) {
    /** Begins at once. */
    fun wake(id: String) = Wake(computers, id, sender, clock)

    /**
     * Lets the waker [helperId] remember the computer [id], so that it may wake it. Only when the person asked for it.
     * [Problem] when the waker cannot be reached.
     */
    suspend fun remember(helperId: String, id: String): WakeStep {
        val computer = computers.list.value.find { it.id == id } ?: throw Problem.Unauthorized
        val helper = computers.list.value.find { it.id == helperId } ?: throw Problem.Unauthorized
        if (computer.mac.isEmpty()) return WakeStep(noMac(computer), WakeStep.Outcome.Failed)
        val refused = ask(computers, clock, helperId, computer.mac.map { Say.remember(computer.name, it) }).filterNotNull()
        return if (refused.isEmpty()) WakeStep("${helper.name} can wake ${computer.name} now.", WakeStep.Outcome.Done)
        else WakeStep("${helper.name} did not remember ${computer.name}.", WakeStep.Outcome.Failed)
    }
}

private fun noMac(c: Computer) = "${c.name} has not told its network address yet. Connect to it once while it is on."

/** `hello` has to name a size, though no pictures come. */
private const val ANY_SIDE = 1600
private const val HELPER_MS = 5_000L
/** A helper sends at most one signal a second. */
private const val BETWEEN_MS = 1_100L

/** Says [messages] to a helper, one after the other: null for each that it did, else why not. */
private suspend fun ask(computers: Computers, clock: Clock, helper: String, messages: List<JsonObject>): List<Problem?> {
    var opened: Opened? = null
    try {
        clock.within(HELPER_MS) { opened = computers.open(helper, ANY_SIDE, forWake = true) }
        val line = opened!!.line
        val answers = messages.mapIndexed { i, message ->
            if (i > 0) clock.sleep(BETWEEN_MS)
            clock.within(HELPER_MS) {
                line.send(message)
                while (true) when (val said = line.receive()) {
                    FromHost.Woken, FromHost.Remembered -> return@within null
                    is FromHost.Error -> return@within said.problem
                    is FromHost.Bye -> throw Problem.NotReached
                    else -> Unit
                }
                @Suppress("UNREACHABLE_CODE") null
            }
        }
        line.bye()
        return answers
    } finally {
        opened?.line?.close()
    }
}

/** One try to wake the computer [id]. It ends by itself, or by [stop]. */
class Wake internal constructor(private val computers: Computers, val id: String, private val sender: PacketSender, private val clock: Clock) {
    companion object {
        const val TRY_MS = 90_000L
        const val PAUSE_MS = 2_000L
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val now = MutableStateFlow(WakeState(emptyList()))
    val state: StateFlow<WakeState> = now.asStateFlow()

    private val running = scope.launch {
        val end = try { run() } catch (p: Problem) { WakeState.End.Failed(p.words) }
        now.update { it.copy(end = end) }
    }

    fun stop() = running.cancel()

    /** Shows that something is being done, then how it went. True when a signal went out. */
    private suspend fun step(doing: String, block: suspend () -> WakeStep): Boolean {
        val begun = WakeStep(doing, WakeStep.Outcome.Doing)
        now.update { it.copy(steps = it.steps + begun) }
        val done = block()
        now.update { s -> s.copy(steps = s.steps.map { if (it === begun) done else it }) }
        return done.outcome == WakeStep.Outcome.Done
    }

    private suspend fun run(): WakeState.End = coroutineScope {
        val all = computers.list.value
        val computer = all.find { it.id == id } ?: throw Problem.Unauthorized
        val until = clock.now() + TRY_MS
        val sent = AtomicBoolean()
        val sending = launch {
            if (computer.mac.isEmpty()) { step(noMac(computer)) { WakeStep(noMac(computer), WakeStep.Outcome.Failed) }; return@launch }
            launch { if (step("Sending the wake-up signal in this network...") { own(computer) }) sent.set(true) }
            for (helper in all) if (helper.id != id && !helper.forgotUs) launch {
                if (step("Asking ${helper.name} to send it...") { helped(helper, computer) }) sent.set(true)
            }
        }
        var end: WakeState.End? = null
        while (end == null) {
            // Asked before the try, so that one try always comes after the last signal.
            val allTried = sending.isCompleted
            end = answer(until - clock.now()) ?: when {
                allTried && !sent.get() -> WakeState.End.Failed("Nothing could be sent, so ${computer.name} was not woken. Be in its network, or pair with a computer or a waker there that is always on.")
                until - clock.now() <= PAUSE_MS -> WakeState.End.Failed(
                    "${computer.name} did not answer. The signal was sent, but nobody can see whether it arrived. Waking must be on in the computer's BIOS and network settings, Macs wake only from sleep, and over Wi-Fi it often does not work.")
                else -> null
            }
            if (end == null) clock.sleep(PAUSE_MS)
        }
        sending.cancel()
        end
    }

    /** Null while nothing answers. Asks for nothing but a welcome. */
    private suspend fun answer(ms: Long): WakeState.End? {
        var opened: Opened? = null
        return try {
            clock.within(ms) { opened = computers.open(id, ANY_SIDE, forWake = true) }
            opened?.line?.bye()
            WakeState.End.Awake
        } catch (p: Problem) {
            when (p) { Problem.NotReached, Problem.CutOff -> null; Problem.Busy -> WakeState.End.Awake; else -> throw p }
        } finally {
            opened?.line?.close()
        }
    }

    private suspend fun own(computer: Computer): WakeStep = withContext(Dispatchers.IO) {
        val networks = try { sender.networks() } catch (_: IOException) { emptyList() }
        if (networks.isEmpty()) return@withContext WakeStep("This device is in no home network, so it cannot send the signal itself.", WakeStep.Outcome.Failed)
        var sent = 0
        for (mac in computer.mac) for (network in networks) for (port in MagicPacket.PORTS) try {
            sender.send(MagicPacket.of(mac), network, port)
            sent++
        } catch (_: IOException) {
            // The others may still work.
        }
        if (sent > 0) WakeStep("This device sent the wake-up signal in its network.", WakeStep.Outcome.Done)
        else WakeStep("This device could not send the signal in its network.", WakeStep.Outcome.Failed)
    }

    private suspend fun helped(helper: Computer, computer: Computer): WakeStep = try {
        val answers = ask(computers, clock, helper.id, computer.mac.map(Say::wake))
        when {
            null in answers -> WakeStep("${helper.name} sent the wake-up signal.", WakeStep.Outcome.Done)
            Problem.Unauthorized in answers -> WakeStep("${helper.name} may not wake ${computer.name} yet. Let it remember this computer first.", WakeStep.Outcome.Failed)
            else -> WakeStep("${helper.name} could not send the signal.", WakeStep.Outcome.Failed)
        }
    } catch (p: Problem) {
        WakeStep(if (p == Problem.Unauthorized) "${helper.name} does not know this device any more." else "${helper.name} cannot be reached.", WakeStep.Outcome.Failed)
    }
}
