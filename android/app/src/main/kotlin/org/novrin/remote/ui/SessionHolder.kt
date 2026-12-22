package org.novrin.remote.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import org.novrin.remote.RemoteApp
import org.novrin.remote.model.Session

/** The one [Session] of the window. It stays when Android builds the screen again. Only for the main thread. */
class SessionHolder(app: Application) : AndroidViewModel(app) {
    private val now = MutableStateFlow<Session?>(null)
    /** Null until it is made. */
    val session: StateFlow<Session?> = now.asStateFlow()

    private var id: String? = null
    private var making: Job? = null
    private var stopped = false

    /** Begins to connect, unless the session with [id] is here already. */
    fun enter(id: String, maxSide: Int) {
        if (this.id == id) return
        leave()
        this.id = id
        making = viewModelScope.launch {
            val made = getApplication<RemoteApp>().parts().session(id, maxSide)
            if (stopped) made.pause()
            now.value = made
        }
    }

    /** A new try after the end of the last one. */
    fun again(maxSide: Int) {
        val id = id ?: return
        leave()
        enter(id, maxSide)
    }

    fun leave() {
        making?.cancel()
        now.value?.bye()
        now.value = null
        id = null
    }

    fun stopped() {
        stopped = true
        now.value?.run { focusLost(); pause() }
    }

    fun started() {
        stopped = false
        now.value?.resume()
    }

    override fun onCleared() = leave()
}
