package org.novrin.remote

import android.app.Activity
import android.os.Build
import android.view.WindowManager
import androidx.test.core.app.ActivityScenario
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadow.api.Shadow
import org.robolectric.shadows.ShadowActivity
import org.robolectric.util.ReflectionHelpers

/** Remembers what Robolectric does not. */
@Implements(Activity::class)
class RecentsActivity : ShadowActivity() {
    var mayBeKept = true
    @Implementation fun setRecentsScreenshotEnabled(enabled: Boolean) { mayBeKept = enabled }
}

/** Android keeps no picture of the window, which may show the screen of a computer, for the list of recent apps. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], shadows = [RecentsActivity::class])
class RecentsTest {
    private val sdk = Build.VERSION.SDK_INT
    private fun version(sdk: Int) = ReflectionHelpers.setStaticField(Build.VERSION::class.java, "SDK_INT", sdk)
    @After fun back(): Unit = version(sdk)

    /** Whether Android may keep a picture, and whether the window is secure. */
    private fun window(): Pair<Boolean, Boolean> {
        var seen: Pair<Boolean, Boolean>? = null
        ActivityScenario.launch(MainActivity::class.java).use { screen ->
            screen.onActivity { seen = Shadow.extract<RecentsActivity>(it).mayBeKept to (it.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0) }
        }
        return seen!!
    }

    @Test fun `from Android 13 on there is no picture, and people can still take screenshots`(): Unit = assertEquals(false to false, window())

    /** Only the number of the version is older here; the call that Android 13 brought must not be made. */
    @Test fun `before Android 13 the window is secure`(): Unit {
        version(Build.VERSION_CODES.S_V2)
        assertEquals(true to true, window())
    }
}
