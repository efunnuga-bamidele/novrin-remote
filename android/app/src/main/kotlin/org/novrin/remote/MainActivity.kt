package org.novrin.remote

import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import org.novrin.remote.ui.About
import org.novrin.remote.ui.RemoteActions
import org.novrin.remote.ui.RemoteScreens
import org.novrin.remote.ui.look.NovrinTheme

class MainActivity : ComponentActivity() {
    private val app get() = application as RemoteApp
    private val model get() = app.model

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The computer's screen is never written down, but Android keeps a picture of the window for the list of recent apps
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) setRecentsScreenshotEnabled(false)
        else window.addFlags(WindowManager.LayoutParams.FLAG_SECURE) // Before Android 13 only this, which stops screenshots too
        // Dark bars whatever the system theme: the backdrop is always dark, so bar icons stay light.
        enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        val version = packageManager.getPackageInfo(packageName, 0).versionName.orEmpty()
        val actions = RemoteActions(model)
        setContent {
            val state by model.state.collectAsState()
            NovrinTheme { RemoteScreens(state, actions, About(app.deviceName, version)) }
        }
        // Not when Android builds the screen again, and not from the list of recent apps: that intent was dealt with
        if (savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) take(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        take(intent)
    }

    /** A pairing link is only handed on, never followed; any app can send one. */
    private fun take(intent: Intent) {
        if (intent.action == Intent.ACTION_VIEW) intent.dataString?.let(model::ask)
    }
}
