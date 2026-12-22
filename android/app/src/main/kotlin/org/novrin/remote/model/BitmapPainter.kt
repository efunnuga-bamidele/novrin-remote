package org.novrin.remote.model

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import org.novrin.remote.core.Picture

/** Pictures as Android bitmaps. */
object BitmapPainter : Painter {
    override fun blank(width: Int, height: Int): Surface? = try {
        BitmapSurface(Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888, false))
    } catch (_: OutOfMemoryError) {
        null
    }
}

private class BitmapSurface(val bitmap: Bitmap) : Surface {
    private val canvas = Canvas(bitmap)
    override val width get() = bitmap.width
    override val height get() = bitmap.height

    override fun copy(from: Surface) = canvas.drawBitmap((from as BitmapSurface).bitmap, 0f, 0f, REPLACE)

    override fun draw(part: Picture): Boolean {
        val how = BitmapFactory.Options().apply { inScaled = false; inPreferredConfig = Bitmap.Config.ARGB_8888 }
        val piece = try {
            BitmapFactory.decodeByteArray(part.frame, Picture.JPEG_AT, part.jpegBytes, how)
        } catch (_: OutOfMemoryError) {
            null
        } ?: return false
        val right = piece.width == part.w && piece.height == part.h
        if (right) canvas.drawBitmap(piece, part.x.toFloat(), part.y.toFloat(), REPLACE)
        piece.recycle()
        return right
    }

    private companion object { val REPLACE = Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC) } }
}

/** For drawing. Give the picture to [Session.shown] once it is on the screen, and do not draw it after a newer one. */
val ScreenPicture.bitmap: Bitmap get() = (surface as BitmapSurface).bitmap
