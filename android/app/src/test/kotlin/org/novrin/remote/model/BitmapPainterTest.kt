package org.novrin.remote.model

import android.graphics.Bitmap
import android.graphics.Color
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.novrin.remote.RemoteApp
import org.novrin.remote.core.Jpeg
import org.novrin.remote.core.Picture
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** With real JPEGs. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BitmapPainterTest {
    private fun jpeg(color: Int, side: Int) = ByteArrayOutputStream().also { Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }.compress(Bitmap.CompressFormat.JPEG, 90, it) }.toByteArray()
    private fun part(jpeg: ByteArray, at: Int, side: Int) = Picture.read(ByteBuffer.allocate(24 + jpeg.size).putInt(1).putInt(0)
        .putShort(32).putShort(32).putShort(at.toShort()).putShort(at.toShort()).putShort(side.toShort()).putShort(side.toShort()).putInt(0).put(jpeg).array())

    @Test fun `parts land in their place`() {
        val red = jpeg(Color.RED, 32)
        assertEquals(32 to 32, Jpeg.size(red, 0))
        val on = BitmapPainter.blank(32, 32)!!
        assertTrue(on.draw(part(red, 0, 32)))
        assertTrue(on.draw(part(jpeg(Color.BLUE, 16), 16, 16)))
        assertFalse(on.draw(part(ByteArray(50), 0, 16)))
        val copy = BitmapPainter.blank(32, 32)!!.also { it.copy(on) }
        val bitmap = ScreenPicture(copy, 1).bitmap
        assertTrue(Color.red(bitmap.getPixel(4, 4)) > 240 && Color.blue(bitmap.getPixel(4, 4)) < 15)
        assertTrue(Color.blue(bitmap.getPixel(24, 24)) > 240 && Color.red(bitmap.getPixel(24, 24)) < 15)
    }

    @Test fun `the app makes its parts once`(): Unit = runBlocking {
        val app = RuntimeEnvironment.getApplication() as RemoteApp
        assertTrue(app.parts() === app.parts())
        assertEquals(emptyList<Any>(), app.parts().computers.list.value)
    }
}
