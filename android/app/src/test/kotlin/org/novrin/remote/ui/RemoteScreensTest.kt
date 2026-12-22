package org.novrin.remote.ui

import android.Manifest
import android.app.Activity
import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.provider.Settings
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.core.app.ActivityOptionsCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureScreenRoboImage
import com.journeyapps.barcodescanner.CaptureActivity
import com.journeyapps.barcodescanner.ScanContract
import kotlinx.coroutines.awaitCancellation
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.novrin.remote.MainActivity
import org.novrin.remote.core.HostAddress
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.PairLink
import org.novrin.remote.core.Problem
import org.novrin.remote.data.Computer
import org.novrin.remote.model.*
import org.novrin.remote.model.WakeStep.Outcome
import org.novrin.remote.ui.look.NovrinTheme
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private const val TABLET = "w1280dp-h800dp-xhdpi"

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w390dp-h844dp-xhdpi")
class RemoteScreensTest {
    @get:Rule val rule = createComposeRule()
    private val restoring = StateRestorationTester(rule)
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val link = "novrinremote://pair?h=192.168.1.20&p=8687&f=${"ab".repeat(32)}&c=7K3QMX9T2B"

    private fun computer(n: Int, name: String, system: HostSystem, forgot: Boolean = false) =
        Computer("$n".repeat(64), name, null, HostAddress.of("192.168.1.1$n", 8687)!!, system, listOf("aa:bb:cc:dd:ee:0$n"), forgot)
    private val desk = computer(1, "Desk", HostSystem.Linux)
    private val attic = computer(2, "Attic", HostSystem.Waker)
    private val old = computer(3, "Old laptop with a long name", HostSystem.Windows, forgot = true)
    private val full = RemoteState(listOf(desk, attic, old))

    private var state by mutableStateOf(RemoteState())
    /** What was asked of the model, and of Android. */
    private val done = mutableListOf<String>()
    private var problem: Problem? = null
    private fun did(what: String) { done += what; problem?.let { throw it } }
    private val actions = RemoteActions(
        { a, c -> did("$a with $c") }, { did("link") }, { did("ask $it"); state = state.copy(links = listOf(Asked(PairLink.parse(it)))) }, { did("yes ${it.link!!.address.label}") },
        { did("closed"); state = state.copy(links = state.links - it) }, { if (state.pairing?.isGoing == false) state = state.copy(pairing = null) }, { state = state.copy(paired = null) }, {},
        { id, name -> did("rename ${id[0]} $name") }, { did("forget ${it[0]}"); state = state.copy(state.computers!!.filter { c -> c.id != it }) },
        { h, c -> did("${h[0]} remembers ${c[0]}"); WakeStep("Attic can wake Desk now.", Outcome.Done) }, { did("wake ${it[0]}") }, { did("stop ${it[0]}") }, { did("close ${it[0]}") },
        { id, typed -> did("address ${id[0]} $typed") }, { watching++; try { awaitCancellation() } finally { watching-- } },
    )
    private var watching = 0
    private val window = object : LifecycleOwner { override val lifecycle = LifecycleRegistry(this) }

    /** Stands in for Android: the question about the camera, and the scanner. */
    private var givesCamera = false
    private var scanned: String? = null
    private val android = object : ActivityResultRegistryOwner {
        override val activityResultRegistry = object : ActivityResultRegistry() {
            override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?) {
                when (contract) {
                    is ActivityResultContracts.RequestPermission -> {
                        done += "may I $input"
                        if (givesCamera) shadowOf(app).grantPermissions(Manifest.permission.CAMERA)
                        dispatchResult(requestCode, givesCamera)
                    }
                    is ScanContract -> {
                        done += "scan"
                        val intent = contract.createIntent(app, input)
                        assertFalse("the scanner turns with the phone", intent.getBooleanExtra("SCAN_ORIENTATION_LOCKED", true))
                        assertEquals("QR_CODE", intent.getStringExtra("SCAN_FORMATS"))
                        dispatchResult(requestCode, if (scanned == null) Activity.RESULT_CANCELED else Activity.RESULT_OK, Intent().putExtra("SCAN_RESULT", scanned))
                    }
                    else -> fail("Unexpected: $contract")
                }
            }
        }
    }


    @Before fun camera(): Unit = shadowOf(app.packageManager).setSystemFeature(PackageManager.FEATURE_CAMERA_ANY, true)

    private fun show(first: RemoteState = RemoteState(emptyList()), start: Nav = Nav()) {
        state = first
        window.lifecycle.currentState = Lifecycle.State.RESUMED
        restoring.setContent {
            CompositionLocalProvider(LocalActivityResultRegistryOwner provides android, LocalLifecycleOwner provides window) { NovrinTheme(motion = false) { RemoteScreens(state, actions, About("My phone", "1.2.3"), start) } }
        }
        rule.waitForIdle()
    }
    private fun sees(text: String) = rule.onAllNodesWithText(text, substring = true, ignoreCase = true).fetchSemanticsNodes().isNotEmpty()
    private fun field(name: String) = rule.onNode(hasContentDescription(name) and hasSetTextAction())
    private fun type(name: String, text: String) = field(name).performTextReplacement(text)
    /** By its words, or by what is read aloud. */
    private fun button(name: String) = rule.onNode((hasText(name) or hasContentDescription(name)) and hasClickAction() and !hasSetTextAction())
    private fun click(name: String) { button(name).performClick(); rule.waitForIdle() }
    private fun answer(name: String) { rule.onNode(hasText(name) and hasClickAction() and hasAnyAncestor(isDialog())).performClick(); rule.waitForIdle() }
    private fun clickInPage(name: String) { button(name).performScrollTo(); click(name) }

    // Pairing

    @Test fun `without a computer the first page has the form`(): Unit {
        show()
        button("Pair").assertIsNotEnabled()
        type("Address or link", "192.168.1.20"); type("Code", "ABCDE-FGHJK")
        clickInPage("Pair")
        assertEquals(listOf("192.168.1.20 with ABCDE-FGHJK"), done)
        state = state.copy(pairing = Pairing("192.168.1.20", false)); rule.waitForIdle()
        button("Pair").assertIsNotEnabled()
        assertTrue(sees("Asking the computer"))
        state = state.copy(pairing = Pairing("192.168.1.20", false, Problem.CodeExpired.words)); rule.waitForIdle()
        assertTrue(sees(Problem.CodeExpired.words))
        button("Pair").assertIsEnabled()
    }

    @Test fun `nothing is shown before the list is read`(): Unit { show(RemoteState()); assertFalse(sees("See, control")) }

    @Test fun `a typed link needs no code`(): Unit {
        show(full, Nav(Page.Add))
        type("Address or link", link)
        field("Code").assertDoesNotExist()
        assertTrue(sees("This link is for the computer at 192.168.1.20."))
        clickInPage("Pair")
        assertEquals(listOf("link"), done)
    }

    @Test fun `the address outlives the screen, a code and a link do not`(): Unit {
        show()
        type("Address or link", "192.168.1.20"); type("Code", "7K3QMX9T2B")
        restoring.emulateSavedInstanceStateRestore()
        field("Address or link").assertTextContains("192.168.1.20")
        assertFalse(sees("7K3QMX9T2B"))
        type("Address or link", "here: ${link.uppercase()}")
        restoring.emulateSavedInstanceStateRestore()
        assertFalse(sees("7K3QMX9T2B"))
    }

    @Test fun `a pairing that was left is shown on the list, with its failure and its success`(): Unit {
        show(full.copy(pairing = Pairing("192.168.1.20", false)), Nav(Page.Add))
        click("Back")
        assertTrue(sees("Pairing with 192.168.1.20: asking"))
        state = state.copy(pairing = Pairing("192.168.1.20", false, "No luck")); rule.waitForIdle()
        assertTrue(sees("No luck"))
        click("OK")
        assertFalse(sees("No luck"))
        click("Settings")
        state = state.copy(paired = desk); rule.waitForIdle()
        assertTrue("the result leads back to the list", sees("Paired with Desk"))
    }

    @Test fun `a link pairs only after a yes`(): Unit {
        show(full.copy(links = listOf(Asked(PairLink.parse(link)), Asked(null))))
        assertTrue(sees("Pair with the computer at 192.168.1.20?"))
        assertFalse("one at a time", sees("not complete"))
        assertEquals(emptyList<String>(), done)
        click("Pair")
        assertEquals(listOf("yes 192.168.1.20"), done)
        state = state.copy(pairing = Pairing("192.168.1.20", true)); rule.waitForIdle()
        button("Cancel").assertIsNotEnabled()
        state = state.copy(pairing = Pairing("192.168.1.20", true, "No luck")); rule.waitForIdle()
        assertTrue(sees("No luck"))
        click("Cancel")
        assertTrue(sees("not complete"))
        click("Close")
        assertEquals(listOf("yes 192.168.1.20", "closed", "closed"), done)
    }

    @Test fun `a link waits for an open question and for a pairing that goes on`(): Unit {
        show(full)
        click("Forget Desk")
        state = state.copy(links = listOf(Asked(PairLink.parse(link)))); rule.waitForIdle()
        assertTrue(sees("Forget Desk?")); assertFalse(sees("Pair with the computer"))
        state = state.copy(pairing = Pairing("192.168.1.9", false)); click("Cancel")
        assertFalse(sees("Pair with the computer"))
        state = state.copy(pairing = null); rule.waitForIdle()
        assertTrue(sees("Pair with the computer"))
    }

    // The camera

    @Test fun `the camera is asked for only when a code is scanned, and the code is asked about`(): Unit {
        givesCamera = true; scanned = link
        show()
        assertEquals(emptyList<String>(), done)
        clickInPage("Scan the QR code")
        assertEquals(listOf("may I ${Manifest.permission.CAMERA}", "scan", "ask $link"), done)
        assertTrue(sees("Pair with the computer at 192.168.1.20?"))
    }

    @Test fun `a refused camera is explained, with a way to the settings`(): Unit {
        show()
        clickInPage("Scan the QR code")
        assertEquals(listOf("may I ${Manifest.permission.CAMERA}"), done)
        assertTrue(sees("may not use the camera"))
        clickInPage("Open the settings of the app")
        assertEquals(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, shadowOf(app).nextStartedActivity.action)
    }

    @Test fun `without a camera there is no button for it`(): Unit {
        shadowOf(app.packageManager).setSystemFeature(PackageManager.FEATURE_CAMERA_ANY, false)
        show()
        assertFalse(sees("QR code"))
    }

    @Test fun `turning the phone does not build the screen again, and the scanner turns too`(): Unit {
        fun info(c: Class<*>) = app.packageManager.getActivityInfo(ComponentName(app, c), 0)
        val kept = ActivityInfo.CONFIG_ORIENTATION or ActivityInfo.CONFIG_SCREEN_SIZE or ActivityInfo.CONFIG_SMALLEST_SCREEN_SIZE or ActivityInfo.CONFIG_SCREEN_LAYOUT or
            ActivityInfo.CONFIG_UI_MODE or ActivityInfo.CONFIG_FONT_SCALE or ActivityInfo.CONFIG_DENSITY
        assertEquals(kept, info(MainActivity::class.java).configChanges and kept)
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED, info(CaptureActivity::class.java).screenOrientation)
    }

    // The list

    @Test fun `a computer connects and wakes, a waker does not, a lost one is paired again`(): Unit {
        show(full)
        assertTrue(sees("Linux") && sees("192.168.1.11"))
        for (name in listOf("Connect to Attic", "Wake Attic", "Connect to Old laptop with a long name")) button(name).assertDoesNotExist()
        clickInPage("Wake Desk")
        state = state.copy(wakes = mapOf(desk.id to Waked(WakeState(listOf(WakeStep("Asking Attic", Outcome.Doing)))))); rule.waitForIdle()
        button("Wake Desk").assertIsNotEnabled()
        assertTrue(sees("Asking Attic"))
        clickInPage("Stop waking Desk")
        state = state.copy(wakes = state.wakes.mapValues { it.value.copy(stopped = true) }); rule.waitForIdle()
        assertTrue(sees("Stopped.")); assertFalse(sees("Asking Attic"))
        clickInPage("Close the steps of Desk")
        assertEquals(listOf("wake 1", "stop 1", "close 1"), done)
        clickInPage("Pair again with Old laptop with a long name")
        field("Address or link").assertTextContains("192.168.1.13")
        click("Back")
        clickInPage("Connect to Desk")
        // The store of this test knows no computer, so the session ends at once
        rule.waitUntil(5_000) { sees("Not connected") }
        click("Back to my computers")
        button("Connect to Desk").assertExists()
    }

    @Test fun `each card says its state in words, and what it means`(): Unit {
        val seen = mapOf(desk.id to Reach(desk.address), attic.id to Reach(attic.address, Problem.NotReached))
        fun says(name: String, words: String) = rule.onNode(hasText(name) and hasText(words)).assertExists()
        show(full)
        says("Desk", "Looking"); says("Attic", "Looking")
        assertFalse("one that forgot this phone is not looked at", rule.onAllNodes(hasText(old.name) and hasText("Looking")).fetchSemanticsNodes().isNotEmpty())
        state = full.copy(reach = seen); rule.waitForIdle()
        says("Desk", "Ready"); says("Attic", "Not reached"); assertTrue(sees(Problem.NotReached.words))
        state = full.copy(reach = seen + (desk.id to Reach(desk.address, Problem.NotReached))); rule.waitForIdle()
        says("Desk", "Asleep or off"); assertTrue(sees("If it is on, look whether"))
        state = full.copy(reach = seen + (desk.id to Reach(desk.address, Problem.OtherCertificate))); rule.waitForIdle()
        says("Desk", "Not reached"); assertTrue(sees(Problem.OtherCertificate.words))
        state = full.copy(listOf(desk.copy(mac = emptyList())), reach = mapOf(desk.id to Reach(desk.address, Problem.NotReached))); rule.waitForIdle()
        says("Desk", "Not reached")
        state = full.copy(listOf(desk.copy(address = attic.address)), reach = seen); rule.waitForIdle()
        says("Desk", "Looking")
    }

    @Test fun `the computers are watched only while the list is on the screen`(): Unit {
        show(full)
        assertEquals(1, watching)
        click("Settings"); assertEquals(0, watching)
        click("Back"); assertEquals(1, watching)
        rule.runOnIdle { window.lifecycle.currentState = Lifecycle.State.CREATED }; rule.waitForIdle()
        assertEquals("in the background", 0, watching)
        rule.runOnIdle { window.lifecycle.currentState = Lifecycle.State.RESUMED }; rule.waitForIdle()
        assertEquals(1, watching)
        clickInPage("Connect to Desk"); assertEquals("during a session", 0, watching)
    }

    @Test fun `a new address is asked for, and a bad one is told in the question`(): Unit {
        show(full)
        clickInPage("Change the address of Desk")
        assertTrue(sees("Only for the same computer"))
        field("Address").assertTextContains("192.168.1.11")
        type("Address", "nowhere at all"); problem = Problem.NotAnAddress; answer("Change")
        assertTrue(sees(Problem.NotAnAddress.words))
        type("Address", "10.0.0.7"); problem = null; answer("Change")
        assertFalse(sees("Only for the same computer"))
        assertEquals(listOf("address 1 nowhere at all", "address 1 10.0.0.7"), done)
    }

    @Test fun `rename, forget and remember ask first and say what went wrong`(): Unit {
        show(full)
        clickInPage("Rename Desk"); type("Name", "Study"); problem = Problem.NotSaved; answer("Rename")
        assertTrue(sees(Problem.NotSaved.words))
        problem = null; answer("Rename")
        assertFalse(sees("Only this phone uses the name"))
        clickInPage("Let Attic wake Desk")
        assertEquals(2, done.size)
        click("Allow")
        assertTrue(sees("Attic can wake Desk now."))
        click("Close")
        clickInPage("Forget Desk"); answer("Forget")
        assertEquals(listOf("rename 1 Study", "rename 1 Study", "2 remembers 1", "forget 1"), done)
        button("Connect to Desk").assertDoesNotExist()
    }

    // Pictures, to be looked at: build/outputs/roborazzi/<size>-*.png

    @OptIn(ExperimentalRoborazziApi::class)
    private fun draw(name: String) { rule.waitForIdle(); captureScreenRoboImage("build/outputs/roborazzi/$name.png") }

    private fun drawAll(size: String) {
        show()
        draw("$size-intro")
        clickInPage("Scan the QR code"); button("Open the settings of the app").performScrollTo(); draw("$size-refused")
        val steps = listOf(WakeStep("This device sent the wake-up signal in its network.", Outcome.Done), WakeStep("Attic may not wake Desk yet. Let it remember this computer first.", Outcome.Failed), WakeStep("Asking Roof to send it...", Outcome.Doing))
        state = full.copy(paired = desk, wakes = mapOf(desk.id to Waked(WakeState(steps)))); draw("$size-list")
        button("Forget ${old.name}").performScrollTo(); draw("$size-list-end")
        state = full.copy(wakes = mapOf(desk.id to Waked(WakeState(steps.take(2), WakeState.End.Failed("Desk did not answer. The signal was sent, but nobody can see whether it arrived."))))); draw("$size-list-failed")
        val reach = mapOf(desk.id to Reach(desk.address), attic.id to Reach(attic.address, Problem.NotReached))
        state = full.copy(reach = reach); button("Connect to Desk").performScrollTo(); draw("$size-state-ready")
        button("Forget Attic").performScrollTo(); draw("$size-state-not-reached")
        state = full.copy(reach = reach + (desk.id to Reach(desk.address, Problem.NotReached))); button("Connect to Desk").performScrollTo(); draw("$size-state-asleep")
        clickInPage("Change the address of Desk"); draw("$size-q-address")
        type("Address", "nowhere at all"); problem = Problem.NotAnAddress; answer("Change"); button("Cancel").performScrollTo(); draw("$size-q-address-bad")
        problem = null; click("Cancel")
        state = full
        clickInPage("Rename Desk"); draw("$size-q-rename"); click("Cancel")
        clickInPage("Forget Desk"); draw("$size-q-forget"); click("Cancel")
        clickInPage("Let Attic wake Desk"); draw("$size-q-remember"); click("Allow"); draw("$size-q-remembered"); click("Close")
        state = full.copy(links = listOf(Asked(PairLink.parse(link))), pairing = Pairing("192.168.1.20", true, Problem.WrongCode.words)); draw("$size-q-link")
        state = full.copy(links = listOf(Asked(null))); draw("$size-q-bad-link"); click("Close")
        clickInPage("Add a computer"); state = full.copy(pairing = Pairing("x", false, Problem.NotReached.words)); draw("$size-add"); click("Back")
        clickInPage("Pair again with ${old.name}"); draw("$size-again"); click("Back")
        click("Settings"); draw("$size-settings")
    }

    @Test fun `pictures on a phone`(): Unit = drawAll("phone")
    @Test fun `pictures with large letters`(): Unit { RuntimeEnvironment.setFontScale(2f); drawAll("large") }
    @Config(qualifiers = TABLET)
    @Test fun `pictures on a tablet`(): Unit = drawAll("tablet")
}
