package org.novrin.remote.ui

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.graphics.Bitmap
import android.graphics.Color
import android.text.InputType
import android.view.KeyEvent
import android.view.View as AndroidView
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.children
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.test.core.app.ActivityScenario
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureScreenRoboImage
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.FutureTask
import kotlin.concurrent.thread
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.novrin.remote.MainActivity
import org.novrin.remote.Parts
import org.novrin.remote.RemoteApp
import org.novrin.remote.core.Problem
import org.novrin.remote.model.Phase
import org.novrin.remote.model.Session
import org.novrin.remote.model.computers
import org.novrin.remote.model.pair
import org.novrin.remote.net.FakeHost
import org.novrin.remote.net.HandClock
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadows.ShadowClipboardManager
import org.robolectric.shadows.ShadowSystemClock

/** The real app, with keys that Robolectric has. */
class SoftApp : RemoteApp() {
    val computers by lazy { computers(File(noBackupFilesDir, "computers"), HandClock()) }
    override fun makeParts() = Parts(computers)
}

/** A clipboard that takes nothing more, as Android's does with a very long text. */
@Implements(ClipboardManager::class)
class FullClipboard : ShadowClipboardManager() {
    @Implementation override fun setPrimaryClip(clip: ClipData) { throw RuntimeException("too large") }
}

/** The picture screen in the real app, against a host. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w390dp-h844dp-xhdpi", application = SoftApp::class)
class SessionPageTest {
    @get:Rule val rule = createEmptyComposeRule()
    private val host = FakeHost()
    private lateinit var screen: ActivityScenario<MainActivity>

    @Before fun open(): Unit {
        runBlocking(Dispatchers.Default) { pair((RuntimeEnvironment.getApplication() as SoftApp).computers, host) }
        screen = ActivityScenario.launch(MainActivity::class.java)
        rule.waitUntil(5_000) { sees("Connect") }
        looksAt(host)
    }
    /** The list knocks at each computer once, and again only after ten seconds or with another list or window. It must not say a word. */
    private fun looksAt(host: FakeHost): Unit = soon { host.next() }.let { assertNull("only a look", soon { it.readAny() }) }
    @After fun close() { screen.close(); host.close() }

    private fun sees(text: String) = rule.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    private fun click(text: String) { rule.onNode((hasText(text) or hasContentDescription(text)) and hasClickAction()).performClick(); rule.waitForIdle() }
    private fun session(): Session? { var s: Session? = null; screen.onActivity { s = ViewModelProvider(it)[SessionHolder::class.java].session.value }; return s }
    private fun phase(what: (Phase?) -> Boolean) = rule.waitUntil(5_000) { what(session()?.state?.value?.phase) }
    private val JsonObject?.t get() = this?.get("t")?.jsonPrimitive?.content
    private fun FakeHost.Viewer.until(t: String): JsonObject { while (true) { val o = read() ?: kotlin.error("hung up before $t"); if (o.t == t) return o } }

    private fun picture() = ByteArrayOutputStream().also { Bitmap.createBitmap(320, 180, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }.compress(Bitmap.CompressFormat.JPEG, 90, it) }.toByteArray()

    /** What the host waits for, while the window goes on. */
    private fun <T> soon(what: () -> T): T {
        val task = FutureTask(what).also { thread(isDaemon = true) { it.run() } }
        rule.waitUntil(10_000) { rule.runOnIdle {}; task.isDone }
        return task.get()
    }
    private fun FakeHost.Viewer.awaits(t: String) = soon { until(t) }
    private fun connect() { click("Connect to Desk"); rule.waitUntil(5_000) { session() != null } }
    private fun connected(welcome: String = FakeHost.WELCOME): FakeHost.Viewer {
        connect()
        val viewer = soon { host.next() }
        soon { viewer.welcome(welcome) }
        assertEquals("view", soon { viewer.read() }.t)
        phase { it == Phase.Open }
        return viewer
    }
    private fun FakeHost.Viewer.sendsPicture(number: Int = 1) {
        val before = session()!!.picture.value
        picture(number, picture(), 320, 180)
        rule.waitUntil(5_000) { session()!!.picture.value !== before }
        rule.waitForIdle()
    }

    @Test fun `it shows the picture, says so to the host, and a finger controls`(): Unit {
        val viewer = connected()
        viewer.sendsPicture()
        rule.onNodeWithContentDescription("The screen of Desk").assertExists()
        assertEquals("1", viewer.awaits("seen")["number"]!!.jsonPrimitive.content)
        viewer.sendsPicture(2)
        assertEquals("2", viewer.awaits("seen")["number"]!!.jsonPrimitive.content)
        rule.onNodeWithContentDescription("The screen of Desk").performTouchInput { click(center) }
        rule.waitForIdle()
        assertEquals("true", viewer.awaits("button")["down"]!!.jsonPrimitive.content)
        assertEquals("false", viewer.awaits("button")["down"]!!.jsonPrimitive.content)
        screen.onActivity { assertTrue(it.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 || keeps(it.window.decorView)) }
    }
    private fun keeps(v: android.view.View): Boolean = v.keepScreenOn || (v is android.view.ViewGroup && (0 until v.childCount).any { keeps(v.getChildAt(it)) })

    private fun AndroidView.compose(): AndroidView? = if (this is ViewRootForTest) this else (this as? ViewGroup)?.children?.firstNotNullOfOrNull { it.compose() }
    private fun <T> onView(what: (AndroidView) -> T): T { var t: T? = null; screen.onActivity { t = what(it.window.decorView.compose()!!) }; rule.waitForIdle(); return t!! }
    private fun real(scan: Int, code: Int) = listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP).map { a -> onView { it.dispatchKeyEvent(KeyEvent(0, 0, a, code, 0, 0, 1, scan)) } }
    /** The next key that the computer hears of. */
    private fun FakeHost.Viewer.key() = awaits("key").let { (if (it["down"]!!.jsonPrimitive.content == "true") "+" else "-") + it["key"]!!.jsonPrimitive.content }

    @Test fun `a real keyboard types without the soft one, and Back stays here`(): Unit {
        val viewer = connected()
        assertEquals(listOf(true, true), real(30, KeyEvent.KEYCODE_A))
        assertEquals(listOf("+KeyA", "-KeyA"), List(2) { viewer.key() })
        assertEquals("a Tab does not walk through the buttons", listOf(true, true), real(15, KeyEvent.KEYCODE_TAB))
        assertEquals(listOf("+Tab", "-Tab"), List(2) { viewer.key() })
        real(158, KeyEvent.KEYCODE_BACK); real(48, KeyEvent.KEYCODE_B)
        assertEquals("nothing of Back", "+KeyB", viewer.key())
    }

    @Test fun `the soft keyboard gives whole words, and a modifier of the row waits for one letter`(): Unit {
        val viewer = connected()
        assertNull("not open yet", onView { Result.success(it.onCreateInputConnection(EditorInfo())) }.getOrNull())
        click("Keyboard")
        val about = EditorInfo()
        val soft = onView { it.onCreateInputConnection(about) }
        assertTrue(about.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
        onView { soft.setComposingText("hé", 1); soft.setComposingText("héllo", 1); soft.commitText("héllo 👋", 1) }
        assertEquals("héllo 👋", viewer.awaits("text")["text"]!!.jsonPrimitive.content)
        click("Ctrl")
        rule.onNodeWithContentDescription("Ctrl").assertIsOn()
        onView { soft.commitText("c", 1) }
        assertEquals(listOf("+ControlLeft", "+KeyC", "-KeyC", "-ControlLeft"), List(4) { viewer.key() })
        rule.onNodeWithContentDescription("Ctrl").assertIsOff()
        onView { soft.deleteSurroundingText(1, 0) }
        assertEquals(listOf("+Backspace", "-Backspace"), List(2) { viewer.key() })
        onView { soft.setComposingText("end", 1) }
        click("Hide keyboard")
        assertEquals("a word is not lost with the keyboard", "end", viewer.awaits("text")["text"]!!.jsonPrimitive.content)
    }

    @Test fun `the Enter of the soft keyboard comes after the word`(): Unit {
        val viewer = connected()
        click("Keyboard")
        val soft = onView { it.onCreateInputConnection(EditorInfo()) }
        onView { soft.setComposingText("ls", 1); soft.performEditorAction(EditorInfo.IME_ACTION_GO) }
        assertEquals("ls", soon { viewer.read() }!!["text"]?.jsonPrimitive?.content)
        assertEquals("+Enter", viewer.key())
    }

    @Test fun `every other key comes after the word too`(): Unit {
        val viewer = connected()
        click("Keyboard")
        val soft = onView { it.onCreateInputConnection(EditorInfo()) }
        fun word() = soon { viewer.read() }!!["text"]?.jsonPrimitive?.content
        onView { soft.setComposingText("ls", 1); soft.sendKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.KEYCODE_ENTER)); soft.finishComposingText() }
        assertEquals("ls", word())
        assertEquals("+Enter", viewer.key())
        onView { soft.sendKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_UP, android.view.KeyEvent.KEYCODE_ENTER)) }
        assertEquals("-Enter", viewer.key())
        onView { soft.setComposingText("name", 1) }
        click("Tab")
        assertEquals("name", word())
        assertEquals("+Tab", viewer.key())
    }

    @Test fun `after lost text nothing is typed before the OK`(): Unit {
        val viewer = connected()
        click("Keyboard")
        val soft = onView { it.onCreateInputConnection(EditorInfo()) }
        onView { soft.commitText("half", 1) }
        viewer.awaits("text"); viewer.hangUp()
        waitFor(Session.TEXT_LOST)
        val second = soon { host.next() }
        soon { second.welcome() }
        phase { it == Phase.Open }
        rule.waitForIdle()
        real(28, KeyEvent.KEYCODE_ENTER)
        click("OK")
        rule.waitUntil(5_000) { session()!!.state.value.mayType }
        rule.waitForIdle()
        assertFalse(sees(Session.TEXT_LOST))
        real(48, KeyEvent.KEYCODE_B)
        assertEquals("+KeyB", second.key())
    }

    @Test fun `Connect again is no OK to lost text`(): Unit {
        val viewer = connected()
        real(30, KeyEvent.KEYCODE_A)
        viewer.awaits("key"); viewer.frame(3, ByteArray(1))
        phase { it is Phase.Ended }
        waitFor(Session.TEXT_LOST)
        val first = session()
        click("Connect again")
        rule.waitUntil(5_000) { session().let { it != null && it !== first && it.state.value.textLost } }
        waitFor(Session.TEXT_LOST)
    }

    @Test fun `after five minutes in the background it is over, and can connect again`(): Unit {
        val viewer = connected()
        screen.moveToState(Lifecycle.State.CREATED)
        viewer.awaits("pause")
        ShadowSystemClock.advanceBy(java.time.Duration.ofMillis(Session.BACKGROUND_MS))
        screen.moveToState(Lifecycle.State.RESUMED)
        waitFor(Session.WAS_AWAY)
        viewer.awaits("bye")
        assertTrue(sees("Connect again"))
    }

    @Test fun `no modifier waits after a stop or without control`(): Unit {
        val viewer = connected()
        click("Ctrl"); rule.onNodeWithContentDescription("Ctrl").assertIsOn()
        screen.moveToState(Lifecycle.State.CREATED); screen.moveToState(Lifecycle.State.RESUMED)
        rule.waitUntil(5_000) { session()!!.state.value.mayControl }
        rule.waitForIdle()
        rule.onNodeWithContentDescription("Ctrl").assertIsOff()
        click("Ctrl")
        viewer.say("""{"t":"state","state":"open","input":false}""")
        rule.waitUntil(5_000) { !session()!!.state.value.input }
        rule.waitForIdle()
        rule.onNodeWithContentDescription("Ctrl").assertIsOff().assertIsNotEnabled()
        viewer.say("""{"t":"rights","rights":["see"]}""")
        rule.waitUntil(5_000) { rule.onAllNodesWithContentDescription("Ctrl").fetchSemanticsNodes().isEmpty() }
        assertFalse(sees("Keyboard"))
    }

    @Test fun `leaving the page says bye`(): Unit {
        val viewer = connected()
        click("Disconnect")
        viewer.awaits("bye")
        assertNull(session())
        assertTrue(sees("My computers"))
    }

    @Test fun `closing the window says bye`(): Unit {
        val viewer = connected()
        screen.moveToState(Lifecycle.State.DESTROYED)
        viewer.awaits("bye")
    }

    @Test fun `stopping lets go of what is held and pauses, starting goes on`(): Unit {
        val viewer = connected()
        viewer.sendsPicture()
        val at = rule.onNodeWithContentDescription("The screen of Desk")
        // On a phone the touchpad is on: a long press holds the button
        at.performTouchInput { down(center); advanceEventTime(Fingers.HOLD_MS + 50) }
        rule.mainClock.advanceTimeBy(Fingers.HOLD_MS + 50)
        rule.waitForIdle()
        assertEquals("true", viewer.awaits("button")["down"]!!.jsonPrimitive.content)
        screen.moveToState(Lifecycle.State.CREATED)
        assertEquals("false", viewer.awaits("button")["down"]!!.jsonPrimitive.content)
        viewer.awaits("pause")
        screen.moveToState(Lifecycle.State.RESUMED)
        viewer.awaits("view")
        assertEquals("one to pair, one look, one session", 3, host.knocks.get())
    }

    @Test fun `a session made while the app is stopped is paused`(): Unit {
        lateinit var holder: SessionHolder
        screen.onActivity { holder = ViewModelProvider(it)[SessionHolder::class.java] }
        screen.moveToState(Lifecycle.State.CREATED)
        org.robolectric.shadows.ShadowLooper.idleMainLooper()
        holder.stopped()
        holder.enter(host.fingerprint, 1600, (RuntimeEnvironment.getApplication() as SoftApp)::parts)
        rule.waitUntil(5_000) { org.robolectric.shadows.ShadowLooper.idleMainLooper(); holder.session.value?.state?.value?.paused == true }
        holder.started()
        rule.waitUntil(5_000) { holder.session.value?.state?.value?.paused == false }
        holder.leave()
    }

    @Test fun `building the screen again keeps the one session`(): Unit {
        val viewer = connected()
        val before = session()
        screen.recreate()
        rule.waitForIdle()
        assertSame(before, session())
        assertEquals(Phase.Open, before!!.state.value.phase)
        assertTrue(sees("Waiting for the picture"))
        assertEquals("one to pair, one look, one session", 3, host.knocks.get())
        viewer.sendsPicture()
        rule.onNodeWithContentDescription("The screen of Desk").assertExists()
    }

    @Test fun `connect again is a new session, and a forgotten device has only the way back`(): Unit {
        val viewer = connected()
        val first = session()
        viewer.say("""{"t":"bye","reason":"stopped"}"""); viewer.hangUp()
        phase { it is Phase.Ended }
        rule.waitForIdle()
        assertTrue(sees("Not connected")); assertTrue(sees("Wake"))
        click("Connect again")
        rule.waitUntil(5_000) { session().let { it != null && it !== first } }
        val second = soon { host.next() }
        soon { second.read() }; second.error("unauthorized"); second.hangUp()
        phase { it == Phase.Ended(Problem.Unauthorized.words) }
        assertNotSame(first, session())
        rule.waitForIdle()
        assertTrue(sees(Problem.Unauthorized.words)); assertFalse(sees("Connect again")); assertFalse(sees("Wake"))
        click("Back to my computers")
        assertTrue(sees("My computers"))
    }

    @Test fun `another device loses its place only after a yes`(): Unit {
        connect()
        val viewer = soon { host.next() }
        soon { viewer.read() }; viewer.error("busy")
        phase { it == Phase.Busy }
        rule.waitForIdle()
        assertTrue(sees("Desk is busy"))
        assertEquals("one to pair, one look, one session", 3, host.knocks.get())
        click("Take over")
        phase { it != Phase.Busy }
    }

    // The menu

    /** With the clipboard and two screens. */
    private val all = FakeHost.WELCOME.replace(""""control"]""", """"control","clipboard"]""")
        .replace(""""main":true}]""", """"main":true},{"id":"2","name":"Left","width":1280,"height":1024,"main":false}]""")
    private val phone get() = RuntimeEnvironment.getApplication().getSystemService(ClipboardManager::class.java)
    private var ClipboardManager.words: String?
        get() = primaryClip?.getItemAt(0)?.text?.toString()
        set(value) = setPrimaryClip(ClipData.newPlainText("", value))
    private fun seesPart(text: String) = rule.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun waitFor(text: String) = rule.waitUntil(5_000) { seesPart(text) }
    private fun item(text: String) = rule.onNode(hasText(text) and hasClickAction())
    private fun FakeHost.Viewer.sendsClipboard(text: String) = say("""{"t":"clipboard","text":"$text"}""")

    @Test fun `the menu has only what this device may do`(): Unit {
        val viewer = connected()
        click("More")
        assertTrue(sees("Lock")); assertTrue(sees("Sleep"))
        assertFalse(sees("Screens")); assertFalse(sees("Send clipboard")); assertFalse(sees("Get clipboard"))
        viewer.say("""{"t":"rights","rights":["see","clipboard"]}""")
        rule.waitUntil(5_000) { sees("Get clipboard") && sees("Send clipboard") }
        assertFalse(sees("Lock")); assertFalse(sees("Sleep"))
        viewer.say("""{"t":"rights","rights":["see"]}""")
        rule.waitUntil(5_000) { !sees("More") }
        assertFalse(sees("Get clipboard"))
    }

    @Test fun `another screen keeps the size, the quality and the pace`(): Unit {
        val viewer = connected(all)
        val before = session()!!.state.value.view
        click("More")
        item("Main, 1920\u00A0×\u00A01080").assertIsSelected()
        click("Left, 1280\u00A0×\u00A01024")
        val asked = viewer.awaits("view")
        assertEquals("2", asked["screen"]!!.jsonPrimitive.content)
        assertEquals(before.copy(screen = "2"), session()!!.state.value.view)
        click("More")
        item("Left, 1280\u00A0×\u00A01024").assertIsSelected(); item("Main, 1920\u00A0×\u00A01080").assertIsNotSelected()
    }

    @Test fun `Lock and Sleep happen only after a yes`(): Unit {
        val viewer = connected()
        click("More"); click("Sleep")
        assertTrue(sees("Put Desk to sleep?"))
        click("Cancel")
        assertFalse(sees("Put Desk to sleep?"))
        click("More"); click("Lock")
        assertTrue(sees("Lock Desk?"))
        click("Lock")
        assertEquals("nothing of Sleep was sent before", "lock", viewer.awaits("action")["action"]!!.jsonPrimitive.content)
        assertFalse(sees("Lock Desk?"))
        click("More"); click("Sleep"); click("Sleep")
        assertEquals("sleep", viewer.awaits("action")["action"]!!.jsonPrimitive.content)
    }

    @Test fun `the question about Lock goes when the control is gone`(): Unit {
        val viewer = connected()
        click("More"); click("Lock")
        viewer.say("""{"t":"state","state":"locked"}""")
        rule.waitUntil(5_000) { !sees("Lock Desk?") }
        click("More")
        item("Lock").assertIsNotEnabled(); item("Sleep").assertIsNotEnabled()
    }

    @Test fun `Send clipboard sends the text and says so, and an empty one is told`(): Unit {
        val viewer = connected(all)
        click("More"); click("Send clipboard")
        waitFor("There is no text in the clipboard of this phone.")
        click("OK")
        assertFalse(seesPart("There is no text"))
        phone.words = "héllo"
        click("More"); click("Send clipboard")
        assertEquals("héllo", viewer.awaits("clipboard")["text"]!!.jsonPrimitive.content)
        soon { viewer.answers() }
        waitFor("Your clipboard was sent to the computer.")
    }

    @Test fun `Get clipboard puts the answer on the phone and says so, and an empty one is told`(): Unit {
        phone.words = "mine"
        val viewer = connected(all)
        click("More"); click("Get clipboard")
        viewer.awaits("get_clipboard")
        viewer.sendsClipboard("")
        waitFor("There is no text in the clipboard of Desk.")
        assertEquals("mine", phone.words)
        click("More"); click("Get clipboard")
        viewer.awaits("get_clipboard")
        viewer.sendsClipboard("theirs")
        waitFor("The clipboard of Desk is on this phone now.")
        assertEquals("theirs", phone.words)
        assertTrue("Android does not show it", phone.primaryClip!!.description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE) == true)
        assertFalse(sees("Take the clipboard of Desk?"))
    }

    @Test fun `text that nobody asked for waits for a yes, also when the screen is built again`(): Unit {
        phone.words = "mine"
        val viewer = connected(all)
        viewer.sendsClipboard("s3cret👋")
        waitFor("Take the clipboard of Desk?")
        assertTrue(seesPart("7 characters")); assertFalse(seesPart("s3cret"))
        screen.recreate()
        waitFor("Take the clipboard of Desk?")
        assertEquals("mine", phone.words)
        click("Take it")
        waitFor("The clipboard of Desk is on this phone now.")
        assertEquals("s3cret👋", phone.words)
        assertFalse(sees("Take the clipboard of Desk?"))
        viewer.sendsClipboard("x")
        waitFor("1 character.")
        click("Cancel")
        assertFalse(sees("Take the clipboard of Desk?"))
        assertEquals("s3cret👋", phone.words)
    }

    @Test fun `an open question about text goes with its session`(): Unit {
        val viewer = connected(all)
        viewer.sendsClipboard("old")
        waitFor("Take the clipboard of Desk?")
        lateinit var holder: SessionHolder
        screen.onActivity { holder = ViewModelProvider(it)[SessionHolder::class.java]; holder.leave() }
        rule.waitForIdle()
        assertNull(holder.offered.value)
        assertFalse(sees("Take the clipboard of Desk?"))
    }

    @Test @Config(shadows = [FullClipboard::class]) fun `text that Android does not take is told`(): Unit {
        val viewer = connected(all)
        click("More"); click("Get clipboard")
        viewer.awaits("get_clipboard")
        viewer.sendsClipboard("long")
        waitFor("The clipboard of Desk is too long for this phone.")
    }

    // The window and the holder

    /** The bar with the clock, and the one with Back. */
    private fun barsAreSeen(): List<Boolean> {
        val insets = onView { ViewCompat.getRootWindowInsets(it)!! }
        return listOf(WindowInsetsCompat.Type.statusBars(), WindowInsetsCompat.Type.navigationBars()).map(insets::isVisible)
    }

    @Test fun `the bars of the system are hidden only over the picture`(): Unit {
        assertEquals(listOf(true, true), barsAreSeen())
        connected()
        assertEquals(listOf(false, false), barsAreSeen())
        click("Disconnect")
        assertEquals(listOf(true, true), barsAreSeen())
    }

    @Test fun `another id is another session, and the first one ends`(): Unit {
        val attic = FakeHost()
        val app = RuntimeEnvironment.getApplication() as SoftApp
        runBlocking(Dispatchers.Default) { pair(app.computers, attic, "Attic") }
        looksAt(host); looksAt(attic)
        val viewer = connected()
        val first = session()!!
        lateinit var holder: SessionHolder
        screen.onActivity { holder = ViewModelProvider(it)[SessionHolder::class.java]; holder.enter(host.fingerprint, 1600, app::parts) }
        rule.waitForIdle()
        assertSame("the same id is the same session", first, session())
        screen.onActivity { holder.enter(attic.fingerprint, 1600, app::parts) }
        viewer.awaits("bye")
        rule.waitUntil(5_000) { session()?.id == attic.fingerprint }
        soon { attic.next().welcome() }
        phase { it == Phase.Open }
        assertEquals(Phase.Ended(null), first.state.value.phase)
        assertEquals("one to pair, two looks, one session", 4, host.knocks.get())
        assertEquals("one to pair, one look, one session", 3, attic.knocks.get())
        screen.onActivity { holder.leave() }
        attic.close()
    }

    @Test fun `a holder that Android clears says bye without the page`(): Unit {
        val store = ViewModelStore()
        val holder = ViewModelProvider(store, ViewModelProvider.NewInstanceFactory())[SessionHolder::class.java]
        screen.onActivity { holder.enter(host.fingerprint, 1600, (RuntimeEnvironment.getApplication() as SoftApp)::parts) }
        val viewer = soon { host.next() }
        soon { viewer.welcome() }
        rule.waitUntil(5_000) { holder.session.value?.state?.value?.phase == Phase.Open }
        screen.onActivity { store.clear() }
        viewer.awaits("bye")
    }

    // Pictures

    @OptIn(ExperimentalRoborazziApi::class)
    private fun draw(name: String) {
        fun save(what: String) { rule.waitForIdle(); captureScreenRoboImage("build/outputs/roborazzi/menu-$name-$what.png") }
        val viewer = connected(all)
        viewer.sendsPicture()
        click("More"); save("open")
        click("Lock"); save("lock"); click("Cancel")
        viewer.sendsClipboard("a".repeat(1234))
        waitFor("Take the clipboard of Desk?"); save("clipboard")
        click("Take it")
        waitFor("The clipboard of Desk is on this phone now."); save("news")
    }
    @Test fun `pictures of the menu upright`(): Unit = draw("upright")
    @Test @Config(qualifiers = "w1280dp-h800dp-xhdpi") fun `pictures of the menu on a tablet`(): Unit = draw("tablet")
    @Test fun `pictures of the menu with large letters`(): Unit { RuntimeEnvironment.setFontScale(2f); screen.recreate(); looksAt(host); draw("large") }
}
