package org.novrin.remote.core

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import kotlinx.serialization.json.JsonObject

/** Every message is a frame: 1 byte type, 4 bytes length (big endian), then the content. */
object Frames {
    const val HEADER = 5
    const val JSON = 1
    const val PICTURE = 2
    const val MAX_JSON = 64 * 1024
    const val MAX_CLIPBOARD = 1024 * 1024
    const val MAX_PICTURE = 16 * 1024 * 1024

    /** The length in a [header], when a host may send such a frame at all. Whether a long JSON frame is a clipboard only [read] can tell. */
    fun length(header: ByteArray): Int {
        val limit = when (header[0].toInt()) {
            JSON -> MAX_CLIPBOARD
            PICTURE -> MAX_PICTURE
            else -> throw Problem.BadAnswer
        }
        return ByteBuffer.wrap(header, 1, 4).int.takeIf { it in 0..limit } ?: throw Problem.BadAnswer
    }

    /** Null for a message that this version does not know: it is ignored. */
    fun read(type: Int, content: ByteArray): FromHost? {
        if (type == PICTURE) return Picture.read(content)
        val text = try { Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(content)).toString() } catch (_: CharacterCodingException) { throw Problem.BadAnswer }
        val o = parseObject(text)
        if (content.size > MAX_JSON && o.text("t") != "clipboard") throw Problem.BadAnswer
        return FromHost.read(o)
    }

    /** The whole frame, ready to send. [Problem.TooLong] when no host would take it. */
    fun json(message: JsonObject): ByteArray {
        val content = message.toString().toByteArray()
        if (content.size > (if (message.text("t") == "clipboard") MAX_CLIPBOARD else MAX_JSON)) throw Problem.TooLong
        return ByteBuffer.allocate(HEADER + content.size).put(JSON.toByte()).putInt(content.size).put(content).array()
    }
}

/**
 * One picture, or one part of it. [frame] holds the JPEG from [JPEG_AT] to its end, not copied.
 * The part lies inside the whole; nothing else about the JPEG is checked here.
 */
class Picture private constructor(
    val number: Long, val screen: Int, val whole: Boolean, val last: Boolean, val width: Int, val height: Int,
    val x: Int, val y: Int, val w: Int, val h: Int, val ms: Long, val frame: ByteArray,
) : FromHost {
    val jpegBytes get() = frame.size - JPEG_AT

    companion object {
        const val JPEG_AT = 24

        fun read(frame: ByteArray): Picture {
            if (frame.size <= JPEG_AT) throw Problem.BadAnswer
            val b = ByteBuffer.wrap(frame)
            fun u32() = b.int.toLong() and 0xffffffffL
            fun u16() = b.short.toInt() and 0xffff
            fun u8() = b.get().toInt() and 0xff
            val number = u32()
            val screen = u8()
            val flags = u8()
            u16()
            val p = Picture(number, screen, flags and 1 != 0, flags and 2 != 0, u16(), u16(), u16(), u16(), u16(), u16(), u32(), frame)
            if (p.w == 0 || p.h == 0 || p.x + p.w > p.width || p.y + p.h > p.height) throw Problem.BadAnswer
            return p
        }
    }
}
