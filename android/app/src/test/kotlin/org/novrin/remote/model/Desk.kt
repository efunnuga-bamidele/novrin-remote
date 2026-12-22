package org.novrin.remote.model

import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import org.novrin.remote.core.Picture
import org.novrin.remote.data.Computers
import org.novrin.remote.data.SoftKeys
import org.novrin.remote.net.Dial
import org.novrin.remote.net.FakeHost
import org.novrin.remote.net.HandClock

const val CODE = "7K3QMX9T2B"

fun computers(folder: File, clock: HandClock): Computers {
    val keys = mutableMapOf<String, SoftKeys>()
    return Computers(folder, Dial(clock)) { synchronized(keys) { keys.getOrPut(it) { SoftKeys() } } }
}

suspend fun CoroutineScope.pair(all: Computers, host: FakeHost, name: String = "Desk") {
    val pairing = async { all.pair(host.address, CODE, "Phone", host.fingerprint) }
    host.next().pair(CODE, hostName = name)
    pairing.await()
}

/** The start of a JPEG of that size; [mark] is what [PaperPainter] writes down, and 0 is a broken one. */
fun jpeg(mark: Int, width: Int = 16, height: Int = 9): ByteArray = ByteBuffer.allocate(21)
    .putShort(0xffd8.toShort()).putShort(0xffc0.toShort()).putShort(17).put(8).putShort(height.toShort()).putShort(width.toShort()).put(ByteArray(9)).put(mark.toByte()).array()

/** Writes down what was drawn, instead of drawing. */
class PaperPainter : Painter {
    val made = CopyOnWriteArrayList<Paper>()
    override fun blank(width: Int, height: Int) = Paper(width, height).also { made += it }
}

class Paper(override val width: Int, override val height: Int) : Surface {
    @Volatile var marks = listOf<Int>()
    override fun copy(from: Surface) { marks = (from as Paper).marks }
    override fun draw(part: Picture): Boolean {
        val mark = part.frame.last().toInt()
        if (mark == 0) return false
        marks = if (part.whole) listOf(mark) else marks + mark
        return true
    }
}
