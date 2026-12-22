package org.novrin.remote.net

import java.io.EOFException
import java.io.IOException
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.SocketException
import java.security.MessageDigest
import java.security.cert.Certificate
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedTrustManager
import kotlin.coroutines.EmptyCoroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.suspendCancellableCoroutine
import org.novrin.remote.core.FromHost
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Say
import org.novrin.remote.core.hex

/** Another certificate than the expected one; [seen] is its fingerprint. Also the message, because coroutines may copy an exception by its message. */
private class OtherCertificate(val seen: String) : CertificateException(seen)

/**
 * Accepts exactly one certificate, by the SHA-256 of its DER bytes; names, dates and authorities are not looked at.
 * Without an [expected] one it refuses every certificate and only says which it saw.
 */
private class Pin(private val expected: String?) : X509ExtendedTrustManager() {
    fun check(leaf: Certificate?) {
        val seen = MessageDigest.getInstance("SHA-256").digest((leaf ?: throw CertificateException("no certificate")).encoded).hex()
        if (seen != expected) throw OtherCertificate(seen)
    }
    override fun checkServerTrusted(chain: Array<X509Certificate>?, authType: String?) = check(chain?.firstOrNull())
    override fun checkServerTrusted(chain: Array<X509Certificate>?, authType: String?, socket: Socket?) = check(chain?.firstOrNull())
    override fun checkServerTrusted(chain: Array<X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain?.firstOrNull())
    override fun checkClientTrusted(chain: Array<X509Certificate>?, authType: String?) = throw CertificateException()
    override fun checkClientTrusted(chain: Array<X509Certificate>?, authType: String?, socket: Socket?) = throw CertificateException()
    override fun checkClientTrusted(chain: Array<X509Certificate>?, authType: String?, engine: SSLEngine?) = throw CertificateException()
    override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
}

/** A line whose host has said welcome. Whoever has it closes [line]. */
class Opened(val line: Line, val welcome: FromHost.Welcome)

/** Lines to hosts known by their certificate, and to nothing else. */
class Dial(private val clock: Clock = Clock.System) {
    companion object {
        /** For the address, the connection and TLS together. */
        const val CONNECT_MS = 8_000L
        /** For the first answer; a host ends a line that has said nothing useful for as long. */
        const val ANSWER_MS = 10_000L
    }

    /** The certificate of whatever answers there. Nothing is sent to it. */
    suspend fun fingerprint(address: HostAddress): String = try {
        connect(address, Pin(null)) { _, _ -> throw Problem.BadAnswer } // cannot happen: that pin lets nothing through
    } catch (e: CertificateException) {
        (e as? OtherCertificate)?.seen ?: throw Problem.BadAnswer
    }

    /** A line on which nothing has been said yet. Whoever has it closes it. */
    suspend fun line(address: HostAddress, fingerprint: String): Line = try {
        connect(address, Pin(fingerprint)) { raw, ssl -> Line(raw, ssl, clock) }
    } catch (_: CertificateException) {
        throw Problem.OtherCertificate
    }

    /**
     * Connects and says hello. [Problem.Unauthorized] means that the host has forgotten this device, [Problem.Busy]
     * that another one is connected: ask, then try again with [takeOver].
     */
    suspend fun open(address: HostAddress, fingerprint: String, token: String, maxSide: Int, takeOver: Boolean = false, forWake: Boolean = false): Opened {
        val line = line(address, fingerprint)
        try {
            line.send(Say.hello(token, maxSide, takeOver, forWake))
            return clock.within(ANSWER_MS) { line.first<FromHost.Welcome>() }.let { Opened(line, it) }
        } catch (t: Throwable) {
            line.close()
            throw t
        }
    }

    /** Asks for a token. Nothing in the answer is to be believed before its proof has been checked. */
    internal suspend fun pair(address: HostAddress, fingerprint: String, name: String, proof: String): FromHost.Paired =
        line(address, fingerprint).use { line ->
            line.send(Say.pair(name, proof))
            clock.within(ANSWER_MS) { line.first<FromHost.Paired>() }
        }

    private suspend inline fun <reified T : FromHost> Line.first(): T {
        while (true) when (val said = receive()) {
            is T -> return said
            is FromHost.Error -> throw said.problem
            is FromHost.Bye -> throw if (said.why == FromHost.Why.Removed) Problem.Unauthorized else Problem.NotReached
            else -> Unit
        }
    }

    /** [CertificateException] for another certificate, [Problem] for everything else that goes wrong. */
    private suspend fun <T> connect(address: HostAddress, pin: Pin, then: (Socket, SSLSocket) -> T): T {
        val raw = Socket(Proxy.NO_PROXY)
        try {
            return clock.within(CONNECT_MS) { detached(raw) { then(raw, handshake(raw, address, pin)) } }
        } catch (t: Throwable) {
            raw.closeQuietly()
            throw if (t is IOException) problem(t) else t
        }
    }

    private fun handshake(raw: Socket, address: HostAddress, pin: Pin): SSLSocket {
        // Only one address is tried, so IPv4 first.
        val ip = InetAddress.getAllByName(address.host).minBy { it is Inet6Address }
        raw.connect(InetSocketAddress(ip, address.port))
        raw.tcpNoDelay = true
        // The number and not the name, because TLS would send a name along, readable for everyone.
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf(pin), null) }.socketFactory
            .createSocket(raw, ip.hostAddress, address.port, true) as SSLSocket
        ssl.enabledProtocols = ssl.supportedProtocols.filter { it == "TLSv1.2" || it == "TLSv1.3" }.toTypedArray()
        ssl.startHandshake()
        // Asked again here, because a resumed TLS session skips the trust manager.
        pin.check(ssl.session.peerCertificates.firstOrNull())
        return ssl
    }

    /** Runs [block], which may hang, on a thread that nobody waits for once this is cancelled; closing [raw] ends it. */
    private suspend fun <T> detached(raw: Socket, block: () -> T): T = suspendCancellableCoroutine { done ->
        done.invokeOnCancellation { raw.closeQuietly() }
        Dispatchers.IO.dispatch(EmptyCoroutineContext, Runnable { done.resumeWith(runCatching(block)) })
    }

    private fun problem(e: IOException): Exception {
        val causes = generateSequence<Throwable>(e) { it.cause }.take(10).toList()
        return causes.filterIsInstance<OtherCertificate>().firstOrNull() ?: when {
            e !is SSLException -> Problem.NotReached
            // Hung up in the middle of the handshake. Android says so only in words.
            causes.any { it is EOFException || it is SocketException || HUNG_UP.containsMatchIn(it.message.orEmpty()) } -> Problem.NotReached
            else -> Problem.BadAnswer
        }
    }

    private val HUNG_UP = Regex("closed|reset|system call", RegexOption.IGNORE_CASE)
}

internal fun Socket.closeQuietly() = try { close() } catch (_: IOException) {}
