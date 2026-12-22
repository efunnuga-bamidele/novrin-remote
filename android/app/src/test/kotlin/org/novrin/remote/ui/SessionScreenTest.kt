package org.novrin.remote.ui

import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View as AndroidView
import androidx.compose.runtime.*
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.KeyNames
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Right
import org.novrin.remote.core.Screen
import org.novrin.remote.data.Computer
import org.novrin.remote.model.*
import org.novrin.remote.ui.look.NovrinTheme
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w390dp-h844dp-xhdpi")
class SessionScreenTest {
    @get:Rule val rule = createComposeRule()
    private val done = mutableListOf<String>()
    private val hands = object : Hands {
        override fun move(to: Spot) { done += "move" }
        override fun button(button: MouseButton, down: Boolean, at: Spot, clicks: Int) { done += "$button ${if (down) "down" else "up"}" }
        override fun scroll(dx: Double, dy: Double) { done += "scroll ${Math.round(dx * 10)} ${Math.round(dy * 10)}" }
        override fun felt() { done += "felt" }
    }
    private val open = SessionState(Phase.Open, "Desk", listOf(Screen("1", "Main", 1920, 1080, true)), View("1", 1600), setOf(Right.See, Right.Control))
    private var state by mutableStateOf<SessionState?>(open)
    private var touchpad by mutableStateOf(false)
    private var forgot by mutableStateOf(false)
    private lateinit var view: AndroidView
    private val typing = Typing({ _, _ -> }, {}, {}).apply { mayControl = true }
    private val desk = Computer("1".repeat(64), "Desk", null, HostAddress.of("192.168.1.11", 8687)!!, HostSystem.Linux, listOf("aa:bb:cc:dd:ee:01"))

    /** Something like a desktop. */
    private val desktop = ImageBitmap(1600, 900).also { b ->
        val c = Canvas(b)
        fun box(x: Float, y: Float, w: Float, h: Float, color: Long) = c.drawRect(x, y, x + w, y + h, Paint().apply { this.color = Color(color) })
        box(0f, 0f, 1600f, 900f, 0xFF2C5F7C); box(0f, 0f, 1600f, 36f, 0xFFDDE3E8); box(200f, 120f, 900f, 600f, 0xFFF6F6F6); box(200f, 120f, 900f, 40f, 0xFFB9C2C9); box(1200f, 200f, 300f, 400f, 0xFFE8B04A)
    }

    private fun show(first: SessionState? = open) {
        state = first
        rule.setContent {
            view = LocalView.current
            val actions = SessionActions(hands, { done += "close" }, { done += "again" }, { done += "take over" }, { done += "try again" }, { done += "noticed" }, { done += "focus lost" })
            NovrinTheme(motion = false) {
                SessionScreen(state, desktop, actions, "Desk", forgot, touchpad, { WakePart(desk, null, RemoteActions()) }) {
                    SessionBar(state, touchpad, { touchpad = it }) { TypingPart(typing, desk.system, true, false) {} }
                }
            }
        }
        rule.waitForIdle()
        done.clear()
    }
    private fun sees(text: String) = rule.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
    private val picture get() = rule.onNodeWithContentDescription("The screen of Desk")
    private fun take() = done.filter { it != "move" }.also { done.clear() }

    // Input

    @Test fun `a long press on the picture is a right click, and a drag drags`(): Unit {
        show()
        picture.performTouchInput { down(center) }
        rule.mainClock.advanceTimeBy(Fingers.HOLD_MS + 50); rule.waitForIdle()
        assertEquals(listOf("felt", "Right down", "Right up"), take())
        picture.performTouchInput { up() }
        picture.performTouchInput { swipe(center, center + androidx.compose.ui.geometry.Offset(100f, 0f)) }
        assertEquals(listOf("Left down", "Left up"), take())
    }

    @Test fun `a touch that Android takes away is no click`(): Unit {
        show()
        picture.performTouchInput { down(center); cancel() }
        rule.waitForIdle()
        assertEquals(emptyList<String>(), take())
        picture.performTouchInput { click(center) }
        assertEquals(listOf("Left down", "Left up"), take())
    }

    @Test fun `without the right to control nothing is sent, and the bar says why`(): Unit {
        show(open.copy(rights = setOf(Right.See)))
        picture.performTouchInput { click(center) }
        assertEquals(emptyList<String>(), done)
        assertTrue(sees("may only look at"))
    }

    /** Through Android's own way in, so that Compose translates it as on a device. */
    private fun android(action: Int, x: Float, y: Float, source: Int, tool: Int, buttons: Int = 0, swipe: Boolean = false, axes: MotionEvent.PointerCoords.() -> Unit = {}) {
        val t = SystemClock.uptimeMillis()
        val p = arrayOf(MotionEvent.PointerProperties().apply { id = 0; toolType = tool })
        val c = arrayOf(MotionEvent.PointerCoords().apply { this.x = x; this.y = y; pressure = 1f; axes() })
        val e = if (!swipe) MotionEvent.obtain(t, t, action, 1, p, c, 0, buttons, 1f, 1f, 1, 0, source, 0)
        else MotionEvent::class.java.methods.first { it.name == "obtain" && it.parameterCount == 16 }.invoke(null, t, t, action, 1, p, c, 0, buttons, 1f, 1f, 1, 0, source, 0, 0, 3) as MotionEvent
        rule.runOnIdle { if (action == MotionEvent.ACTION_SCROLL || action == MotionEvent.ACTION_HOVER_MOVE) view.dispatchGenericMotionEvent(e) else view.dispatchTouchEvent(e) }
        rule.waitForIdle()
    }

    @Test fun `a wheel turned up or left is positive`(): Unit {
        show()
        val (x, y) = view.width / 2f to view.height / 2f - 40
        android(MotionEvent.ACTION_SCROLL, x, y, InputDevice.SOURCE_MOUSE, MotionEvent.TOOL_TYPE_MOUSE) { setAxisValue(MotionEvent.AXIS_VSCROLL, 1f) }
        assertEquals(listOf("scroll 0 10"), take())
        android(MotionEvent.ACTION_SCROLL, x, y, InputDevice.SOURCE_MOUSE, MotionEvent.TOOL_TYPE_MOUSE) { setAxisValue(MotionEvent.AXIS_HSCROLL, -1f) }
        assertEquals("AXIS_HSCROLL is -1 to the left", listOf("scroll 10 0"), take())
    }

    @Test fun `a mouse presses its own buttons at once`(): Unit {
        show()
        val (x, y) = view.width / 2f to view.height / 2f - 40
        android(MotionEvent.ACTION_HOVER_MOVE, x, y, InputDevice.SOURCE_MOUSE, MotionEvent.TOOL_TYPE_MOUSE)
        assertTrue("move" in done); done.clear()
        android(MotionEvent.ACTION_DOWN, x, y, InputDevice.SOURCE_MOUSE, MotionEvent.TOOL_TYPE_MOUSE, MotionEvent.BUTTON_SECONDARY)
        assertEquals(listOf("Right down"), take())
        android(MotionEvent.ACTION_UP, x, y, InputDevice.SOURCE_MOUSE, MotionEvent.TOOL_TYPE_MOUSE)
        assertEquals(listOf("Right up"), take())
    }

    @Test fun `two fingers on a hardware touchpad scroll and do not drag`(): Unit {
        show()
        val (x, y) = view.width / 2f to view.height / 2f - 40
        fun swipe(action: Int, y: Float) = android(action, x, y, InputDevice.SOURCE_MOUSE, MotionEvent.TOOL_TYPE_FINGER, swipe = true)
        swipe(MotionEvent.ACTION_DOWN, y)
        repeat(3) { swipe(MotionEvent.ACTION_MOVE, y + 48 * (it + 1)) }
        swipe(MotionEvent.ACTION_UP, y + 144)
        assertEquals("48 px are one line of 24 dp, with the content going down", listOf("scroll 0 10", "scroll 0 10", "scroll 0 10"), take())
        picture.performTouchInput { click(center) }
        assertEquals(listOf("Left down", "Left up"), take())
    }

    // Words

    @Test fun `what hides the picture is said`(): Unit {
        show()
        for ((s, words) in listOf(
            open.copy(locked = true) to "The computer is locked", open.copy(rights = emptySet()) to "may not see the screen",
            open.copy(screenForbidden = true) to Problem.NoScreenPermission.words, open.copy(screens = emptyList()) to "no screen to show",
        )) {
            state = s; rule.waitForIdle()
            assertTrue(words, sees(words))
            picture.assertDoesNotExist()
            assertEquals(words, s.screenForbidden, sees("Try again"))
        }
        state = open.copy(screenForbidden = true); rule.waitForIdle()
        rule.onNodeWithText("Try again").performClick()
        assertEquals("try again", done.last())
    }

    @Test fun `the bar folds and Disconnect stays`(): Unit {
        show()
        rule.onNodeWithText("Touchpad").performClick(); assertTrue(touchpad)
        rule.onNodeWithContentDescription("Hide the bar").performClick()
        assertFalse(sees("Touchpad"))
        rule.onNodeWithText("Disconnect").performClick()
        assertEquals("close", done.last())
        rule.onNodeWithContentDescription("Show the bar").performClick()
        assertTrue(sees("Touchpad"))
    }

    // Pictures

    @OptIn(ExperimentalRoborazziApi::class)
    private fun draw(name: String) {
        touchpad = true
        show()
        for ((what, s) in listOf(
            "open" to open, "again" to open.copy(phase = Phase.Again), "busy" to open.copy(phase = Phase.Busy), "ended" to open.copy(phase = Phase.Ended(Problem.NotReached.words)),
            "locked" to open.copy(locked = true), "nopicture" to open.copy(screenForbidden = true),
        )) {
            state = s; rule.waitForIdle()
            captureScreenRoboImage("build/outputs/roborazzi/session-$name-$what.png")
        }
        state = open.copy(notice = Session.TEXT_LOST)
        typing.keys.toggle(KeyNames.CONTROL)
        rule.waitForIdle()
        captureScreenRoboImage("build/outputs/roborazzi/session-$name-keys.png")
    }
    @Test fun `pictures upright`(): Unit = draw("upright")
    @Test @Config(qualifiers = "w844dp-h390dp-land-xhdpi") fun `pictures across`(): Unit = draw("across")
    @Test @Config(qualifiers = "w1280dp-h800dp-xhdpi") fun `pictures on a tablet`(): Unit = draw("tablet")
    @Test fun `pictures with large letters`(): Unit { RuntimeEnvironment.setFontScale(2f); draw("large") }
}
