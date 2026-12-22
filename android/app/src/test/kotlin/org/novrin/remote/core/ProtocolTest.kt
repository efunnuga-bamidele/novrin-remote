package org.novrin.remote.core

import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class ProtocolTest {
    private val sample = Json.parseToJsonElement(File(System.getProperty("novrin.fixtures")!!, "protocol.json").readText()).jsonObject
    private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private fun header(type: Int, length: Int) = bytes("%02x%08x".format(type, length))
    private fun read(json: String) = Frames.read(Frames.JSON, json.toByteArray())
    private fun refused(what: String, block: () -> Unit) = assertEquals(Problem.BadAnswer, assertThrows(Problem::class.java, block, what))
    private fun JsonObject.isJson(json: String) = assertEquals(Json.parseToJsonElement(json), this)

    @Test fun `the shared ping comes out exactly`(): Unit {
        val frame = bytes(sample.getValue("ping_frame").jsonPrimitive.content)
        assertArrayEquals(frame, Frames.json(Say.ping(1)))
        assertEquals(frame.size - Frames.HEADER, Frames.length(frame.copyOf(Frames.HEADER)))
        assertEquals(FromHost.Ping(1), Frames.read(frame[0].toInt(), frame.drop(Frames.HEADER).toByteArray()))
    }

    @Test fun `the shared picture is read exactly`(): Unit {
        val s = sample.getValue("picture_frame").jsonObject
        fun n(key: String) = s.getValue(key).jsonPrimitive
        val frame = bytes(n("hex").content)
        assertEquals(frame.size - Frames.HEADER, Frames.length(frame.copyOf(Frames.HEADER)))
        val p = Frames.read(frame[0].toInt(), frame.drop(Frames.HEADER).toByteArray()) as Picture
        assertEquals(listOf(n("number").long, n("ms").long), listOf(p.number, p.ms))
        assertEquals(listOf("screen", "width", "height", "x", "y", "w", "h", "jpeg_bytes").map { n(it).int }, listOf(p.screen, p.width, p.height, p.x, p.y, p.w, p.h, p.jpegBytes))
        assertEquals(listOf(n("whole").boolean, n("last").boolean), listOf(p.whole, p.last))
        assertArrayEquals(bytes("ffd8ffd9"), p.frame.copyOfRange(Picture.JPEG_AT, p.frame.size))
    }

    @Test fun `numbers in a picture have no sign, and a part lies inside the whole`(): Unit {
        fun picture(x: Int, y: Int, w: Int, h: Int, jpeg: String = "ff") = Picture.read(bytes("ffffffff" + "ff" + "02" + "0000" + "ea60" + "ea60" + "%04x%04x%04x%04x".format(x, y, w, h) + "fffffffe" + jpeg))
        val p = picture(59_000, 0, 1000, 60_000)
        assertEquals(listOf(4294967295L, 4294967294L, 255L, 60_000L, 59_000L), listOf(p.number, p.ms, p.screen.toLong(), p.width.toLong(), p.x.toLong()))
        assertEquals(false to true, p.whole to p.last)
        refused("too far right") { picture(59_001, 0, 1000, 60_000) }
        refused("too far down") { picture(0, 1, 1, 60_000) }
        refused("no width") { picture(0, 0, 0, 1) }
        refused("no JPEG") { picture(0, 0, 1, 1, "") }
        refused("half a header") { Picture.read(ByteArray(10)) }
    }

    @Test fun `limits of frames`(): Unit {
        assertEquals(1 shl 20, Frames.length(header(1, 1 shl 20)))
        assertEquals(16 shl 20, Frames.length(header(2, 16 shl 20)))
        for ((type, length) in listOf(1 to (1 shl 20) + 1, 2 to (16 shl 20) + 1, 0 to 1, 3 to 1, 255 to 1, 1 to -1, 2 to Int.MIN_VALUE)) refused("$type $length") { Frames.length(header(type, length)) }
    }

    @Test fun `only a clipboard may be longer than 64 KB`(): Unit {
        fun long(t: String, size: Int) = """{"t":"$t","text":"""".let { it + "a".repeat(size - it.length - 2) + "\"}" }
        assertNull(read(long("later", 64 * 1024)))
        refused("a long message") { read(long("later", 64 * 1024 + 1)) }
        assertTrue((read(long("clipboard", 64 * 1024 + 1)) as FromHost.Clipboard).text.length > 65_000)
        assertThrows(Problem.TooLong::class.java) { Frames.json(Say.clipboard("a".repeat(1 shl 20))) }
        assertThrows(Problem.TooLong::class.java) { Frames.json(Say.remember("a".repeat(1 shl 16), "")) }
        assertEquals(1, Frames.json(Say.clipboard("a".repeat(1_000_000)))[0])
    }

    @Test fun `broken JSON is refused, unknown things are ignored`(): Unit {
        for (bad in listOf("", "{", "[]", "1", "null", "[".repeat(60_000))) refused(bad.take(9)) { read(bad) }
        refused("not UTF-8") { Frames.read(1, bytes("7b2274223a22ff227d")) }
        for (unknown in listOf("{}", """{"t":"dance"}""", """{"t":5}""", """{"t":"ping"}""")) assertNull(read(unknown), unknown)
        assertEquals(FromHost.Woken, read("""{"t":"woken","more":[1]}"""))
    }

    @Test fun `welcome and its changes`(): Unit {
        val w = read("""{"t":"welcome","host_name":" Desk\nPC ","system":"windows","rights":["see","control","fly"],"screens":[{"id":"1","name":"Main","width":2560,"height":1440,"main":true},{"id":"2","width":0,"height":5},7],"mac":["AA:bb:cc:dd:ee:ff","x"],"state":"open"}""") as FromHost.Welcome
        assertEquals(FromHost.Welcome("Desk PC", HostSystem.Windows, setOf(Right.See, Right.Control), listOf(Screen("1", "Main", 2560, 1440, true)), listOf("aa:bb:cc:dd:ee:ff"), FromHost.State(locked = false, input = true)), w)
        assertEquals(FromHost.State(locked = true, input = false), read("""{"t":"state","state":"locked","input":false}"""))
        assertEquals(FromHost.Rights(setOf(Right.See, Right.Clipboard)), read("""{"t":"rights","rights":["see","clipboard"]}"""))
        assertEquals(HostSystem.Waker, (read("""{"t":"welcome","system":"waker"}""") as FromHost.Welcome).system)
        assertEquals(HostSystem.Unknown, (read("""{"t":"welcome","system":"beos"}""") as FromHost.Welcome).system)
    }

    @Test fun `errors and goodbyes`(): Unit {
        val codes = mapOf("unauthorized" to Problem.Unauthorized, "wrong_code" to Problem.WrongCode, "code_expired" to Problem.CodeExpired, "too_many_tries" to Problem.TooManyTries,
            "not_home_network" to Problem.NotHomeNetwork, "busy" to Problem.Busy, "no_screen_permission" to Problem.NoScreenPermission, "internal" to Problem.Internal, "new" to Problem.Internal)
        for ((code, problem) in codes) assertEquals(FromHost.Error(problem), read("""{"t":"error","code":"$code","message":"m"}"""))
        for ((why, meant) in mapOf("off" to FromHost.Why.Off, "taken_over" to FromHost.Why.TakenOver, "removed" to FromHost.Why.Removed, "disconnected" to FromHost.Why.Disconnected, "x" to FromHost.Why.Disconnected))
            assertEquals(FromHost.Bye(meant), read("""{"t":"bye","why":"$why"}"""))
    }

    @Test fun `a token of another shape is refused`(): Unit {
        val token = sample.getValue("token").jsonPrimitive.content
        assertEquals(token, (read("""{"t":"paired","token":"$token","proof":"p"}""") as FromHost.Paired).token)
        for (bad in listOf("", token.dropLast(1), token + "A", token.dropLast(1) + "=")) refused(bad) { read("""{"t":"paired","token":"$bad","proof":"p"}""") }
        refused("no proof") { read("""{"t":"paired","token":"$token"}""") }
    }

    @Test fun `what a viewer says`(): Unit {
        Say.pair("My phone", "ab").isJson("""{"t":"pair","v":1,"name":"My phone","kind":"android","proof":"ab"}""")
        Say.hello("T", 2560).isJson("""{"t":"hello","v":1,"token":"T","codecs":["jpeg"],"max_side":2560}""")
        Say.hello("T", 9, takeOver = true, forWake = true).isJson("""{"t":"hello","v":1,"token":"T","codecs":["jpeg"],"max_side":9,"take_over":true,"for":"wake"}""")
        Say.view("1", 1600, 60, 15).isJson("""{"t":"view","screen":"1","max_side":1600,"quality":60,"fps":15}""")
        Say.seen(7).isJson("""{"t":"seen","number":7}""")
        Say.move(-0.5, Double.NaN).isJson("""{"t":"move","x":0.0,"y":0.0}""")
        Say.button(MouseButton.Left, true, 0.5, 2.0).isJson("""{"t":"button","button":"left","down":true,"x":0.5,"y":1.0,"clicks":1}""")
        Say.scroll(0.0, -3.0).isJson("""{"t":"scroll","dx":0.0,"dy":-3.0}""")
        Say.key("KeyA", true).isJson("""{"t":"key","key":"KeyA","down":true}""")
        Say.action(HostAction.Lock).isJson("""{"t":"action","action":"lock"}""")
        Say.getClipboard().isJson("""{"t":"get_clipboard"}""")
        Say.wake("aa:bb:cc:dd:ee:ff").isJson("""{"t":"wake","mac":"aa:bb:cc:dd:ee:ff"}""")
        Say.bye().isJson("""{"t":"bye","why":"disconnected"}""")
    }

    @Test fun `long texts go in pieces that no character is cut by`(): Unit {
        val text = "a" + "👋".repeat(1500)
        val pieces = Say.text(text).map { (it.getValue("text") as JsonPrimitive).content }
        assertEquals(listOf(1000, 501), pieces.map { it.codePointCount(0, it.length) })
        assertEquals(text, pieces.joinToString(""))
        assertEquals(emptyList<JsonObject>(), Say.text(""))
    }

    @Test fun `keys by their place`(): Unit {
        val places = mapOf(1 to "Escape", 11 to "Digit0", 15 to "Tab", 16 to "KeyQ", 25 to "KeyP", 29 to "ControlLeft", 30 to "KeyA", 38 to "KeyL", 43 to "Backslash", 44 to "KeyZ", 50 to "KeyM",
            54 to "ShiftRight", 57 to "Space", 59 to "F1", 68 to "F10", 70 to "ScrollLock", 83 to "NumpadDecimal", 88 to "F12", 100 to "AltRight", 111 to "Delete", 125 to "MetaLeft", 127 to "ContextMenu", 194 to "F24", 0 to null, 84 to null)
        for ((code, name) in places) assertEquals(name, KeyNames.ofScanCode(code), "$code")
        val named = KeyNames.run { listOf(ESCAPE, TAB, ENTER, BACKSPACE, DELETE, SPACE, META, CONTROL, ALT, SHIFT, UP, DOWN, LEFT, RIGHT, HOME, END, PAGE_UP, PAGE_DOWN) }
        assertEquals(emptyList<String>(), named - KeyNames.all)
    }
}
