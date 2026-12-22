package org.novrin.remote.core

/** What a JPEG says about itself, read without unpacking it. */
internal object Jpeg {
    /** Width and height of the JPEG that starts at [from]; null when that is none. */
    fun size(bytes: ByteArray, from: Int): Pair<Int, Int>? {
        fun u8(i: Int) = bytes[i].toInt() and 0xff
        fun u16(i: Int) = (u8(i) shl 8) or u8(i + 1)
        if (bytes.size < from + 2 || u16(from) != 0xffd8) return null
        var at = from + 2
        while (at + 9 <= bytes.size && u8(at) == 0xff) {
            when (val marker = u8(at + 1)) {
                0xff -> at++ // a fill byte
                0xc4, 0xc8, 0xcc -> at += 2 + u16(at + 2)
                in 0xc0..0xcf -> return u16(at + 7) to u16(at + 5)
                // The data or the end, before any size.
                in 0xd0..0xda, 0x00, 0x01 -> return null
                else -> at += 2 + u16(at + 2)
            }
        }
        return null
    }
}
