package org.novrin.remote.core

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

enum class HostSystem { Mac, Windows, Linux, Waker, Unknown;
    val id get() = name.lowercase()
    companion object { fun of(id: String?) = entries.find { it.id == id } ?: Unknown }
}

enum class Right { See, Control, Clipboard;
    companion object { internal fun read(o: JsonObject): Set<Right> = o.texts("rights").mapNotNull { r -> entries.find { it.name.lowercase() == r } }.toSet() }
}

/** [width] and [height] are pixels. */
data class Screen(val id: String, val name: String, val width: Int, val height: Int, val main: Boolean) {
    internal companion object {
        fun read(o: JsonObject): List<Screen> = o.each("screens") { s ->
            val side = { key: String -> s.whole(key)?.takeIf { it in 1..100_000 }?.toInt() }
            Screen(s.text("id") ?: return@each null, oneLine(s.text("name").orEmpty()).orEmpty(), side("width") ?: return@each null, side("height") ?: return@each null, s.flag("main") == true)
        }
    }
}

private val MAC = Regex("[0-9a-f]{2}(:[0-9a-f]{2}){5}")
internal fun macs(o: JsonObject): List<String> = o.texts("mac").map { it.lowercase() }.filter(MAC::matches).distinct().take(32)

/** What a host says: these messages, and [Picture]. */
sealed interface FromHost {
    /** Nothing in here is to be believed before [Proof.hostIsRight] says so. */
    class Paired(val token: String, val hostName: String?, val system: HostSystem, val mac: List<String>, val proof: String) : FromHost
    data class Welcome(
        val hostName: String?, val system: HostSystem, val rights: Set<Right>, val screens: List<Screen>, val mac: List<String>, val state: State,
    ) : FromHost
    data class Screens(val screens: List<Screen>) : FromHost
    data class Rights(val rights: Set<Right>) : FromHost
    /** [locked]: no pictures come. [input] is false while the computer itself does not let the app control it. */
    data class State(val locked: Boolean, val input: Boolean) : FromHost
    data class Bye(val why: Why) : FromHost
    data class Error(val problem: Problem) : FromHost
    /** Empty when the host has no text to give. */
    class Clipboard(val text: String) : FromHost
    data object Woken : FromHost
    data object Remembered : FromHost
    data class Ping(val n: Long) : FromHost
    data class Pong(val n: Long) : FromHost

    enum class Why(val words: String) {
        Off("Novrin Remote was switched off on the computer."),
        Disconnected("The computer ended the connection."),
        TakenOver("Another device has taken over."),
        Removed("This device was removed on the computer. Pair again."),
    }

    companion object {
        /** Null for a message that this version does not know. */
        fun read(o: JsonObject): FromHost? = when (o.text("t")) {
            "paired" -> Paired(
                o.text("token")?.takeIf { TOKEN.matches(it) } ?: throw Problem.BadAnswer,
                oneLine(o.text("host_name").orEmpty()), HostSystem.of(o.text("system")), macs(o), o.text("proof") ?: throw Problem.BadAnswer,
            )
            "welcome" -> Welcome(oneLine(o.text("host_name").orEmpty()), HostSystem.of(o.text("system")), Right.read(o), Screen.read(o), macs(o), state(o))
            "screens" -> Screens(Screen.read(o))
            "rights" -> Rights(Right.read(o))
            "state" -> state(o)
            "bye" -> Bye(when (o.text("why")) { "off" -> Why.Off; "taken_over" -> Why.TakenOver; "removed" -> Why.Removed; else -> Why.Disconnected })
            "error" -> Error(Problem.of(o.text("code")))
            "clipboard" -> o.text("text")?.let(::Clipboard)
            "woken" -> Woken
            "remembered" -> Remembered
            "ping" -> o.whole("n")?.let(::Ping)
            "pong" -> o.whole("n")?.let(::Pong)
            else -> null
        }

        private fun state(o: JsonObject) = State(o.text("state") == "locked", o.flag("input") != false)

        /** 32 bytes in base64url without padding. */
        private val TOKEN = Regex("[A-Za-z0-9_-]{43}")
    }
}

enum class MouseButton { Left, Right, Middle }
enum class HostAction { Lock, Sleep }

/** What a viewer says. Positions are fractions of the chosen screen. */
object Say {
    const val MAX_TEXT = 1000

    private fun say(t: String, vararg fields: Pair<String, Any?>) = JsonObject(buildMap {
        put("t", JsonPrimitive(t))
        for ((key, value) in fields) when (value) {
            null -> Unit
            is String -> put(key, JsonPrimitive(value))
            is Boolean -> put(key, JsonPrimitive(value))
            is Number -> put(key, JsonPrimitive(value))
            is List<*> -> put(key, JsonArray(value.map { JsonPrimitive(it as String) }))
            else -> error(key)
        }
    })

    /** Not a number (a view without a size) would be broken JSON and end the connection. */
    private fun fraction(v: Double) = if (v.isNaN()) 0.0 else v.coerceIn(0.0, 1.0)

    fun ping(n: Long) = say("ping", "n" to n)
    fun pong(n: Long) = say("pong", "n" to n)
    /** [name] as [Proof.cleanName] gives it, the same as in the proof. */
    fun pair(name: String, proof: String) = say("pair", "v" to 1, "name" to name, "kind" to "android", "proof" to proof)
    fun hello(token: String, maxSide: Int, takeOver: Boolean = false, forWake: Boolean = false) =
        say("hello", "v" to 1, "token" to token, "codecs" to listOf("jpeg"), "max_side" to maxSide, "take_over" to true.takeIf { takeOver }, "for" to "wake".takeIf { forWake })
    fun bye() = say("bye", "why" to "disconnected")

    fun view(screen: String, maxSide: Int, quality: Int, fps: Int) = say("view", "screen" to screen, "max_side" to maxSide, "quality" to quality, "fps" to fps)
    fun pause() = say("pause")
    fun seen(number: Long) = say("seen", "number" to number)

    fun move(x: Double, y: Double) = say("move", "x" to fraction(x), "y" to fraction(y))
    fun button(button: MouseButton, down: Boolean, x: Double, y: Double, clicks: Int = 1) =
        say("button", "button" to button.name.lowercase(), "down" to down, "x" to fraction(x), "y" to fraction(y), "clicks" to clicks)
    /** In lines; positive as on a wheel turned up or left. */
    fun scroll(dx: Double, dy: Double) = say("scroll", "dx" to dx.takeIf { it.isFinite() }, "dy" to dy.takeIf { it.isFinite() })
    /** [key] is one of [KeyNames]. */
    fun key(key: String, down: Boolean) = say("key", "key" to key, "down" to down)
    /** In pieces, because a host ignores a longer text whole. */
    fun text(text: String): List<JsonObject> = buildList {
        var from = 0
        while (from < text.length) {
            val to = text.offsetByCodePoints(from, minOf(MAX_TEXT, text.codePointCount(from, text.length)))
            add(say("text", "text" to text.substring(from, to)))
            from = to
        }
    }
    fun clipboard(text: String) = say("clipboard", "text" to text)
    fun getClipboard() = say("get_clipboard")
    fun action(action: HostAction) = say("action", "action" to action.name.lowercase())

    fun wake(mac: String) = say("wake", "mac" to mac)
    fun remember(name: String, mac: String) = say("remember", "name" to name, "mac" to mac)
}
