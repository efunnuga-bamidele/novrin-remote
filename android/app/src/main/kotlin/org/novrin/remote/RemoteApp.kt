package org.novrin.remote

import android.app.Application
import android.os.Build
import android.provider.Settings
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import org.novrin.remote.core.Proof
import org.novrin.remote.data.Computers
import org.novrin.remote.model.BitmapPainter
import org.novrin.remote.model.PacketSender
import org.novrin.remote.model.RemoteModel
import org.novrin.remote.model.Session
import org.novrin.remote.model.UdpSender
import org.novrin.remote.model.Waking

/** Holds the one set of [Parts] of the app. */
open class RemoteApp : Application() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // Off the main thread, because it reads files. Never backed up: the tokens stay on this device.
    private val making = scope.async(start = CoroutineStart.LAZY) { makeParts() }

    /** Outlives every screen. */
    val model by lazy { RemoteModel(scope, { deviceName }) { parts() } }

    /** What other computers call this phone: its name in the settings of Android. */
    val deviceName: String get() = Proof.cleanName(Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL.orEmpty())

    suspend fun parts(): Parts = making.await()

    /** Tests put in other ones. */
    protected open fun makeParts() = Parts(Computers(File(noBackupFilesDir, "computers")))
}

class Parts(val computers: Computers, sender: PacketSender = UdpSender) {
    val waking = Waking(computers, sender)

    /** Begins to connect at once. [maxSide]: the longer side of the picture, in pixels. */
    fun session(id: String, maxSide: Int) = Session(computers, id, BitmapPainter, maxSide)
}
