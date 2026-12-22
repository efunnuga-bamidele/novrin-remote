package org.novrin.remote.net

import java.io.DataInputStream
import java.io.EOFException
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.SSLSocket
import kotlin.concurrent.thread
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.novrin.remote.core.HostAddress

/**
 * A host on 127.0.0.1 that a test plays by hand: [next] gives each viewer that got through TLS, and the test says what
 * the host says. Everything here blocks, at most five seconds; call it from another thread than the viewer's.
 */
class FakeHost(private val certificate: HeldCertificate = certificate(), port: Int = 0) : AutoCloseable {
    companion object {
        const val TOKEN = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        const val WELCOME = """{"t":"welcome","host_name":"Desk","system":"linux","rights":["see","control"],"screens":[{"id":"1","name":"Main","width":1920,"height":1080,"main":true}],"mac":["aa:bb:cc:dd:ee:ff"],"state":"open"}"""
        fun certificate(): HeldCertificate = HeldCertificate.Builder().commonName("Novrin Remote").build()
    }

    private val door = ServerSocket(port, 20, InetAddress.getByName("127.0.0.1"))
    private val tls = HandshakeCertificates.Builder().heldCertificate(certificate).build().sslSocketFactory()
    private val viewers = LinkedBlockingQueue<Viewer>()
    private val open = CopyOnWriteArrayList<Socket>()

    val fingerprint = MessageDigest.getInstance("SHA-256").digest(certificate.certificate.encoded).joinToString("") { "%02x".format(it) }
    val address = HostAddress.of("127.0.0.1", door.localPort)!!
    /** Connections that came, and those that ended before a single byte of content. */
    val knocks = AtomicInteger()
    val turnedAway = AtomicInteger()

    init {
        thread(isDaemon = true) {
            try {
                while (true) {
                    val raw = door.accept()
                    open += raw
                    knocks.incrementAndGet()
                    thread(isDaemon = true) {
                        try {
                            raw.soTimeout = 5_000
                            val ssl = tls.createSocket(raw, null, raw.port, true) as SSLSocket
                            ssl.useClientMode = false
                            ssl.startHandshake()
                            viewers += Viewer(raw, ssl)
                        } catch (_: IOException) {
                            turnedAway.incrementAndGet()
                            raw.close()
                        }
                    }
                }
            } catch (_: IOException) {}
        }
    }

    /** The next viewer; with TLS 1.3 this can be one that is about to hang up because of the certificate. */
    fun next(): Viewer = viewers.poll(5, TimeUnit.SECONDS) ?: error("no viewer came")

    override fun close() {
        door.close()
        open.forEach { it.close() }
    }

    inner class Viewer(private val raw: Socket, private val ssl: SSLSocket) {
        private val from = DataInputStream(ssl.inputStream)
        /** The numbers of the pings and pongs that [read] has gone past. */
        val pings = mutableListOf<Long>()
        val pongs = mutableListOf<Long>()

        /** The next message that is no ping or pong; null when the viewer has hung up. */
        fun read(): JsonObject? {
            while (true) {
                val o = readAny() ?: return null
                when (o.t) { "ping" -> pings += o.n; "pong" -> pongs += o.n; else -> return o }
            }
        }

        /** Answers the pings that [read] went past, and the one that comes next or is sent because of that. */
        fun answers() {
            pings.lastOrNull()?.let { say("""{"t":"pong","n":$it}""") }
            pings.clear()
            val o = generateSequence { readAny() }.first { it.t != "pong" }
            check(o.t == "ping") { o }
            say("""{"t":"pong","n":${o.n}}""")
        }

        fun readAny(): JsonObject? = try {
            check(from.readByte().toInt() == 1) { "a viewer sends only JSON" }
            Json.parseToJsonElement(ByteArray(from.readInt()).also(from::readFully).decodeToString()).jsonObject
        } catch (e: EOFException) { null } catch (e: java.net.SocketTimeoutException) { throw e } catch (e: IOException) { null }

        private val JsonObject.t get() = getValue("t").jsonPrimitive.content
        private val JsonObject.n get() = getValue("n").jsonPrimitive.content.toLong()

        fun raw(bytes: ByteArray) = ssl.outputStream.write(bytes)
        fun frame(type: Int, content: ByteArray) = raw(ByteBuffer.allocate(5 + content.size).put(type.toByte()).putInt(content.size).put(content).array())
        fun say(json: String) = frame(1, json.toByteArray())
        fun error(code: String) = say("""{"t":"error","code":"$code","message":"plain words"}""")
        /** One part of a picture; [flags] 1 = whole picture, 2 = last part. */
        fun picture(number: Int, jpeg: ByteArray, width: Int = 16, height: Int = 9, x: Int = 0, y: Int = 0, w: Int = width, h: Int = height, flags: Int = 3, ms: Int = 0) {
            val b = ByteBuffer.allocate(24 + jpeg.size).putInt(number).put(0).put(flags.toByte()).putShort(0)
            for (v in listOf(width, height, x, y, w, h)) b.putShort(v.toShort())
            frame(2, b.putInt(ms).put(jpeg).array())
        }

        /** Reads `hello`, which it returns, and says welcome. */
        fun welcome(answer: String = WELCOME): JsonObject = (read() ?: kotlin.error("no hello")).also { check(it.t == "hello") { it }; say(answer) }

        /** Reads `pair`, checks the viewer's proof as a host does, and answers `paired` with [proof], or `wrong_code`. Then closes. */
        fun pair(code: String, token: String = TOKEN, hostName: String = "Desk", proof: String = prove(code, "novrin-remote-host-v1|$fingerprint|$token")): JsonObject {
            val asked = read() ?: kotlin.error("no pair")
            val right = asked["proof"]?.jsonPrimitive?.content == prove(code, "novrin-remote-pair-v1|$fingerprint|${asked["name"]?.jsonPrimitive?.content}")
            if (right) say("""{"t":"paired","token":"$token","device_id":"../device","host_name":"$hostName","system":"linux","mac":["aa:bb:cc:dd:ee:ff"],"proof":"$proof"}""") else error("wrong_code")
            hangUp()
            return asked
        }

        private fun prove(code: String, message: String) = Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(code.toByteArray(), "HmacSHA256")); doFinal(message.toByteArray()) }.joinToString("") { "%02x".format(it) }

        /** After what was said has gone out. */
        fun hangUp() = raw.close()
    }
}
