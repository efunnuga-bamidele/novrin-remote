package org.novrin.remote

import android.content.Intent
import android.net.Uri
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.novrin.remote.core.Problem
import org.novrin.remote.model.CODE
import org.novrin.remote.net.FakeHost
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** From the intent of a link to the computer it names, through the real app. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w390dp-h844dp-xhdpi")
class MainActivityTest {
    @get:Rule val rule = createEmptyComposeRule()
    private val host = FakeHost()
    @After fun close(): Unit = host.close()

    @Test fun `a link only asks, and its pairing outlives the screen`(): Unit {
        val app = RuntimeEnvironment.getApplication() as RemoteApp
        val link = "novrinremote://pair?h=127.0.0.1&p=${host.address.port}&f=${host.fingerprint}&c=$CODE"
        ActivityScenario.launch<MainActivity>(Intent(Intent.ACTION_VIEW, Uri.parse(link), app, MainActivity::class.java)).use { screen ->
            rule.waitUntil(5_000) { app.model.state.value.computers != null }
            rule.onNodeWithText("Pair with the computer at ${host.address.label}?").assertExists()
            Thread.sleep(300)
            assertEquals("nobody said yes", 0, host.knocks.get())
            rule.onNode(hasText("Pair") and hasClickAction() and hasAnyAncestor(isDialog())).performClick()
            val viewer = host.next()
            screen.recreate()
            assertEquals("the intent is not taken twice", 1, app.model.state.value.links.size)
            rule.onNodeWithText("Asking the computer").assertExists()
            viewer.read(); viewer.error("code_expired"); viewer.hangUp()
            rule.waitUntil(5_000) { app.model.state.value.pairing?.isGoing == false }
            rule.onNodeWithText(Problem.CodeExpired.words).assertExists()
        }
        assertEquals(1, host.knocks.get())
    }
}
