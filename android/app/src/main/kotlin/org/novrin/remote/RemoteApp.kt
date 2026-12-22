package org.novrin.remote

import android.app.Application
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import org.novrin.remote.data.Computers
import org.novrin.remote.model.BitmapPainter
import org.novrin.remote.model.Session
import org.novrin.remote.model.UdpSender
import org.novrin.remote.model.Waking

/** Holds the one set of [Parts] of the app. */
class RemoteApp : Application() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // Off the main thread, because it reads files. Never backed up: the tokens stay on this device.
    private val making = scope.async(start = CoroutineStart.LAZY) { Parts(Computers(File(noBackupFilesDir, "computers"))) }

    suspend fun parts(): Parts = making.await()
}

class Parts(val computers: Computers) {
    val waking = Waking(computers, UdpSender)

    /** Begins to connect at once. [maxSide]: the longer side of the picture, in pixels. */
    fun session(id: String, maxSide: Int) = Session(computers, id, BitmapPainter, maxSide)
}
