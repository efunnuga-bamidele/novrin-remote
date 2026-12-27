package org.novrin.remote.core

import java.net.URI
import java.net.URISyntaxException
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

internal fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun Char.isAsciiDigit() = this in '0'..'9'
private fun Char.isAsciiWord() = isAsciiDigit() || this in 'a'..'z' || this in 'A'..'Z'

/** A name to show on one line: no control characters, none that turn the direction of writing, at most 60 characters. */
internal fun oneLine(name: String): String? {
    val clean = name.replace(Regex("[\\x00-\\x1f\\x7f-\\x9f\\u2028-\\u202e\\u2066-\\u2069]+"), " ").trim()
    return clean.codePoints().limit(60).toArray().let { String(it, 0, it.size) }.trim().ifEmpty { null }
}

object PairingCode {
    /** The ten characters in capitals, or sixteen from a computer that can be reached from anywhere; case, spaces and dashes do not matter, and O, I and L are read as digits. */
    fun normalise(typed: String): String? {
        val code = StringBuilder()
        for (c in typed) {
            if (c.isWhitespace() || c in "-\u2010\u2011\u2012\u2013\u2014\u2212") continue
            if (c.code > 127) return null
            code.append(when (val u = c.uppercaseChar()) { 'O' -> '0'; 'I', 'L' -> '1'; else -> u })
        }
        return code.toString().takeIf { it.length in listOf(10, 16) && it.all { c -> c in "0123456789ABCDEFGHJKMNPQRSTVWXYZ" } }
    }
}

object Proof {
    fun viewer(code: String, fingerprint: String, name: String) = make(code, "novrin-remote-pair-v1|$fingerprint|$name")
    fun hostIsRight(proof: String, code: String, fingerprint: String, token: String) =
        MessageDigest.isEqual(make(code, "novrin-remote-host-v1|$fingerprint|$token").toByteArray(), proof.toByteArray())

    private fun make(code: String, message: String) =
        Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(code.toByteArray(), "HmacSHA256")); doFinal(message.toByteArray()) }.hex()

    /** The name as the host will read it: it replaces the same characters, and the proof has to be about the same name. */
    fun cleanName(name: String): String = oneLine(name) ?: "Android"
}

/** Where a host is: an address or a name, and a port. Only made by [of] and [typed], which check it. */
@ConsistentCopyVisibility
data class HostAddress private constructor(val host: String, val port: Int) {
    val label get() = (if (':' in host) "[$host]" else host) + (if (port == 8687) "" else ":$port")

    companion object {
        fun of(host: String, port: Int): HostAddress? = host.lowercase().let { if (port in 1..65535 && isSound(it)) HostAddress(it, port) else null }

        /** What people type: `10.66.0.1`, `computer.local:8687`, `https://10.66.0.1:8687/`, `[fd00::1]:8687`, `fd00::1`. */
        fun typed(typed: String): HostAddress? {
            var t = typed.trim()
            if (t.startsWith("https://", ignoreCase = true)) t = t.drop(8)
            t = t.removeSuffix("/")
            var port = "8687"
            if (t.startsWith("[")) {
                val end = t.indexOf(']')
                if (end < 0) return null
                val rest = t.substring(end + 1)
                if (rest.isNotEmpty()) { if (rest[0] != ':') return null; port = rest.drop(1) }
                t = t.substring(1, end)
                if (':' !in t) return null
            } else if (t.count { it == ':' } == 1) {
                port = t.substringAfter(':')
                t = t.substringBefore(':')
            }
            return number(port)?.let { of(t, it) }
        }

        internal fun number(s: String): Int? = if (s.length in 1..5 && s.all { it.isAsciiDigit() }) s.toInt() else null

        private fun isSound(host: String): Boolean {
            if (host.isEmpty() || host.length > 253) return false
            if (':' in host) {
                val zone = host.substringAfter('%', "x")
                return isIpv6(host.substringBefore('%')) && zone.isNotEmpty() && zone.all { it.isAsciiWord() }
            }
            val labels = host.split('.')
            if (!labels.all { l -> l.length in 1..63 && l.first() != '-' && l.last() != '-' && l.all { it.isAsciiWord() || it == '-' } }) return false
            // "2130706433" and "0x7f.1" are addresses in disguise
            return !labels.last()[0].isAsciiDigit() || isIpv4(host)
        }

        private fun isIpv4(s: String) = s.split('.').let { p -> p.size == 4 && p.all { n -> n.length in 1..3 && n.all { it.isAsciiDigit() } && n.toInt() <= 255 && (n.length == 1 || n[0] != '0') } }

        private fun isIpv6(s: String): Boolean {
            val halves = s.split("::")
            if (halves.size > 2) return false
            val groups = halves.map { if (it.isEmpty()) emptyList() else it.split(':') }
            var count = groups.sumOf { it.size }
            val last = groups.last().lastOrNull()
            val tail = last != null && '.' in last
            if (tail) { if (!isIpv4(last)) return false; count++ }
            val plain = groups.flatten().let { if (tail) it.dropLast(1) else it }
            return plain.all { g -> g.length in 1..4 && g.all { it.isAsciiDigit() || it in 'a'..'f' } } && if (halves.size == 2) count <= 7 else count == 8
        }
    }
}

/** `novrinremote://pair?h=…&p=…&f=…&c=…`. Any web page or app can send one: ask the user before pairing. */
class PairLink private constructor(val address: HostAddress, val fingerprint: String, val code: String) {
    companion object {
        fun parse(link: String): PairLink? {
            val text = link.trim()
            if (text.length > 600) return null
            val u = try { URI(text) } catch (_: URISyntaxException) { return null }
            if (!u.scheme.equals("novrinremote", true) || !u.rawAuthority.equals("pair", true) || u.rawPath.orEmpty() !in listOf("", "/") || u.rawFragment != null) return null
            val found = mutableMapOf<String, String>()
            for (q in u.rawQuery.orEmpty().split('&')) {
                val key = q.substringBefore('=')
                if (key in listOf("h", "p", "f", "c") && found.put(key, decode(q.substringAfter('=', ""))) != null) return null
            }
            val address = HostAddress.of(found["h"] ?: return null, HostAddress.number(found["p"] ?: return null) ?: return null) ?: return null
            val fingerprint = found["f"]?.lowercase()?.takeIf { f -> f.length == 64 && f.all { it in "0123456789abcdef" } } ?: return null
            return PairLink(address, fingerprint, PairingCode.normalise(found["c"] ?: return null) ?: return null)
        }

        /** Percent signs only: a plus stays a plus. [URI] has already refused broken ones. */
        private fun decode(s: String) = java.net.URLDecoder.decode(s.replace("+", "%2B"), "UTF-8")
    }
}
