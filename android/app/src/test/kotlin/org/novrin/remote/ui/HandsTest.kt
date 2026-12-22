package org.novrin.remote.ui

import android.view.KeyEvent
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.novrin.remote.core.KeyNames
import org.novrin.remote.core.MouseButton

class SightTest {
    private val wide = Sight(1000f, 1000f, 2000, 1000)

    @Test fun `a picture is fitted in the middle, and only it has places`(): Unit {
        assertEquals(listOf(0f, 250f, 1000f, 500f), listOf(wide.left, wide.top, wide.shownWidth, wide.shownHeight))
        assertFalse(wide.holds(500f, 200f)); assertTrue(wide.holds(500f, 300f))
        assertEquals(Spot(.5, .5), wide.spot(500f, 500f))
        assertEquals(Spot(1.0, 0.0), wide.spot(5000f, 0f))
        assertEquals(Spot(0.0, 0.0), Sight().spot(3f, 3f)); assertFalse(Sight().holds(0f, 0f))
    }

    @Test fun `what is under the fingers stays there, and there is never a gap`(): Unit {
        val near = wide.zoomed(4f, 250f, 500f)
        assertEquals(wide.spot(250f, 500f), near.spot(250f, 500f))
        assertEquals(0f, near.panned(9999f, 0f).left)
        assertEquals(1000f, near.panned(-9999f, 0f).let { it.left + it.shownWidth })
        assertEquals(wide.left to wide.top, near.zoomed(.01f, 0f, 0f).let { it.left to it.top })
        assertEquals(Sight.MOST, wide.zoomed(99f, 0f, 0f).zoom)
    }

    @Test fun `another window keeps the middle, another shape of picture begins anew`(): Unit {
        val near = wide.zoomed(4f, 250f, 500f)
        val turned = near.sized(800f, 600f, 1000, 500)
        assertEquals(4f, turned.zoom)
        val (a, b) = near.spot(500f, 500f) to turned.spot(400f, 300f)
        assertEquals(a.x, b.x, 1e-4); assertEquals(a.y, b.y, 1e-4)
        assertEquals(1f, near.sized(1000f, 1000f, 1000, 1000).zoom)
    }

    @Test fun `the pointer stays in sight, and near looks ask for more pixels`(): Unit {
        val moved = wide.zoomed(4f, 0f, 500f).showing(Spot(1.0, .5), 50f)
        assertTrue(moved.xOf(Spot(1.0, .5)) <= 1000f)
        assertEquals(listOf(1280, 2000, 2560, 3200), listOf(Sight.side(800, 1f), Sight.side(2000, 1f), Sight.side(1280, 2f), Sight.side(2000, 2f)))
    }
}

/** Writes down what is done, in hundredths of the picture. */
private class Notes : Hands {
    val all = mutableListOf<String>()
    private fun Spot.words() = "${Math.round(x * 100)},${Math.round(y * 100)}"
    override fun move(to: Spot) { all += "move ${to.words()}" }
    override fun button(button: MouseButton, down: Boolean, at: Spot, clicks: Int) { all += "$button ${if (down) "down" else "up"} ${at.words()} x$clicks" }
    override fun scroll(dx: Double, dy: Double) { all += "scroll $dx $dy" }
    override fun felt() { all += "felt" }
    fun take() = all.toList().also { all.clear() }
}

class FingersTest {
    private val notes = Notes()
    /** The picture fills 1000 x 500, from y = 250. */
    private val fingers = Fingers(10f, 20f, notes).apply { sight = Sight(1000f, 1000f, 1000, 500); mayControl = true }
    private fun touch(now: Long, vararg at: Pair<Int, Int>) = fingers.touch(at.mapIndexed { i, (x, y) -> Finger(i.toLong(), x.toFloat(), y.toFloat()) }, now)

    @Test fun `a tap is a click where the finger is, two are a double click`(): Unit {
        touch(0, 500 to 500); touch(50)
        assertEquals(listOf("Left down 50,50 x1", "Left up 50,50 x1"), notes.take())
        touch(150, 510 to 500); touch(200)
        assertEquals("Left down 51,50 x2", notes.take()[0])
        touch(900, 500 to 500); touch(950)
        assertEquals("Left down 50,50 x1", notes.take()[0])
        touch(2000, 500 to 100); touch(2050)
        assertEquals("beside the picture", emptyList<String>(), notes.take())
    }

    private fun assertEquals(what: String, expected: Any, actual: Any) = org.junit.jupiter.api.Assertions.assertEquals(expected, actual, what)

    @Test fun `a long press is a right click and nothing more`(): Unit {
        touch(0, 500 to 500)
        assertEquals(500L, fingers.holdAt)
        fingers.held()
        touch(600, 700 to 500); touch(700)
        assertEquals(listOf("felt", "Right down 50,50 x1", "Right up 50,50 x1"), notes.take())
        assertNull(fingers.holdAt)
    }

    @Test fun `a moving finger drags from where it began, also past the edge`(): Unit {
        touch(0, 500 to 500); touch(20, 520 to 500)
        assertEquals("perhaps a pinch", emptyList<String>(), notes.take())
        touch(80, 600 to 500); touch(90, 600 to 0, 900 to 900); touch(100)
        assertEquals(listOf("Left down 50,50 x1", "move 60,50", "move 60,0", "Left up 60,0 x1"), notes.take())
    }

    @Test fun `a drag lets go when it is stopped, and does not begin again`(): Unit {
        touch(0, 500 to 500); touch(80, 600 to 500); notes.take()
        fingers.mayControl = false
        assertEquals(listOf("Left up 60,50 x1"), notes.take())
        fingers.mayControl = true
        touch(100, 700 to 500); touch(110)
        assertEquals(emptyList<String>(), notes.take())
    }

    @Test fun `two fingers tap for a right click, slide to scroll and pinch to zoom`(): Unit {
        touch(0, 500 to 500); touch(30, 500 to 500, 600 to 500); touch(90, 600 to 500); touch(100)
        assertEquals(listOf("Right down 50,50 x1", "Right up 50,50 x1"), notes.take())
        touch(1000, 400 to 500, 600 to 500); touch(1020, 400 to 540, 600 to 540); touch(1040)
        assertEquals(listOf("move 50,58", "scroll 0.0 2.0"), notes.take())
        touch(2000, 400 to 500, 600 to 500); touch(2020, 300 to 500, 700 to 500)
        assertEquals(2f, fingers.sight.zoom)
        assertEquals(-500f, fingers.sight.left)
        touch(2040); touch(3000, 400 to 500, 600 to 500); touch(3020, 500 to 500, 700 to 500)
        assertEquals("zoomed, two fingers move the picture", -400f, fingers.sight.left)
        assertEquals(emptyList<String>(), notes.take())
    }

    @Test fun `the touchpad moves the pointer, clicks at it, and drags after a long press`(): Unit {
        fingers.touchpad = true
        touch(0, 10 to 10); touch(20, 30 to 10); touch(30, 130 to 10); touch(40)
        assertEquals(listOf("move 64,50"), notes.take())
        touch(500, 900 to 900); touch(520); touch(600, 100 to 900); touch(620)
        assertEquals(listOf("Left down 64,50 x1", "Left up 64,50 x1", "Left down 64,50 x2", "Left up 64,50 x2"), notes.take())
        touch(2000, 10 to 10); fingers.held(); touch(2600, 110 to 10); touch(2700)
        assertEquals(listOf("felt", "Left down 64,50 x1", "move 78,50", "Left up 78,50 x1"), notes.take())
        fingers.sight = fingers.sight.zoomed(4f, 0f, 0f)
        touch(3000, 400 to 500, 600 to 500); touch(3020, 400 to 520, 600 to 520); touch(3040)
        assertEquals(listOf("scroll 0.0 1.0"), notes.take())
    }

    @Test fun `without control fingers only move the picture`(): Unit {
        fingers.mayControl = false
        touch(0, 500 to 500); touch(40); assertNull(fingers.holdAt)
        fingers.sight = fingers.sight.zoomed(2f, 500f, 500f)
        touch(500, 500 to 500); touch(520, 600 to 500); touch(530)
        assertEquals(-400f, fingers.sight.left)
        assertEquals(emptyList<String>(), notes.take())
    }

    @Test fun `a mouse moves, clicks twice, and lets go outside of the picture`(): Unit {
        val mouse = Mouse(30f, notes)
        val left = setOf(MouseButton.Left)
        assertNull(mouse.mouse(fingers.sight, 500f, 100f, left, 0))
        for ((down, at) in listOf(emptySet<MouseButton>() to 0L, left to 10L, emptySet<MouseButton>() to 20L, left to 90L)) mouse.mouse(fingers.sight, 500f, 500f, down, at)
        mouse.mouse(fingers.sight, 500f, 0f, emptySet(), 200)
        assertEquals(listOf("move 50,50", "Left down 50,50 x1", "Left up 50,50 x1", "Left down 50,50 x2", "Left up 50,0 x2"), notes.take())
        mouse.mouse(fingers.sight, 500f, 500f, setOf(MouseButton.Right), 300); mouse.gone(Spot(.5, .5))
        assertEquals("Right up 50,50 x1", notes.take().last())
    }
}

class KeysTest {
    private val done = mutableListOf<String>()
    private val keys = Keys({ name, down -> done += (if (down) "+" else "-") + name }, { done += "\"$it\"" })
    private fun take() = done.joinToString(" ").also { done.clear() }

    @Test fun `modifiers of the row are for one key`(): Unit {
        keys.toggle(KeyNames.CONTROL); keys.toggle(KeyNames.ALT); keys.press(KeyNames.DELETE); keys.press(KeyNames.UP)
        assertEquals("+ControlLeft +AltLeft +Delete -Delete -AltLeft -ControlLeft +ArrowUp -ArrowUp", take())
        keys.toggle(KeyNames.CONTROL); keys.type("c"); keys.type("c")
        assertEquals("+ControlLeft +KeyC -KeyC -ControlLeft \"c\"", take())
        keys.toggle(KeyNames.SHIFT); keys.toggle(KeyNames.SHIFT); keys.press(KeyNames.TAB)
        assertEquals("+Tab -Tab", take())
        keys.toggle(KeyNames.META); keys.type("né"); assertEquals(emptySet<String>(), keys.waiting)
    }

    @Test fun `typed lines are the Enter key`(): Unit { keys.type("hé\r\nyou\n"); assertEquals("\"hé\" +Enter -Enter \"you\" +Enter -Enter", take()) }

    @Test fun `real keys go by their place, keys of the screen by their meaning`(): Unit {
        assertTrue(keys.event(30, KeyEvent.KEYCODE_Q, true, 'q'.code)); assertTrue(keys.event(30, KeyEvent.KEYCODE_Q, false, 'q'.code))
        assertEquals("+KeyA -KeyA", take())
        keys.event(0, KeyEvent.KEYCODE_DEL, true, 0); keys.event(0, KeyEvent.KEYCODE_DEL, false, 0); keys.event(0, KeyEvent.KEYCODE_7, true, '7'.code)
        assertEquals("+Backspace -Backspace \"7\"", take())
        assertFalse(keys.event(158, KeyEvent.KEYCODE_BACK, true, 0)); assertFalse(keys.event(114, KeyEvent.KEYCODE_VOLUME_DOWN, true, 0))
        keys.toggle(KeyNames.META); keys.event(29, KeyEvent.KEYCODE_CTRL_LEFT, true, 0); keys.event(38, KeyEvent.KEYCODE_L, true, 'l'.code)
        assertEquals("+ControlLeft +MetaLeft +KeyL -KeyL -MetaLeft", take())
    }
}
