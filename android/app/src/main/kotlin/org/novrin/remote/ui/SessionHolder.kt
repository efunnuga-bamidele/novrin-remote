package org.novrin.remote.ui

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import org.novrin.remote.Parts
import org.novrin.remote.model.Clip
import org.novrin.remote.model.Session

/** The one [Session] of the window. It stays when Android builds the screen again. Only for the main thread. */
class SessionHolder : ViewModel() {
    private val now = MutableStateFlow<Session?>(null)
    /** Null until it is made. */
    val session: StateFlow<Session?> = now.asStateFlow()

    private val offer = MutableStateFlow<Clip?>(null)
    /** Text that the computer sent without being asked, until the person answers. It is kept only here, never in a saved state. */
    val offered: StateFlow<Clip?> = offer.asStateFlow()

    private var id: String? = null
    private var making: Job? = null
    private var stopped = false

    /** Begins to connect, unless the session with [id] is here already. */
    fun enter(id: String, maxSide: Int, parts: suspend () -> Parts) {
        if (this.id == id) return
        leave()
        this.id = id
        making = viewModelScope.launch {
            val made = parts().session(id, maxSide)
            if (stopped) made.pause()
            now.value = made
        }
    }

    /** A new try after the end of the last one. */
    fun again(maxSide: Int, parts: suspend () -> Parts) {
        val id = id ?: return
        leave()
        enter(id, maxSide, parts)
    }

    fun leave() {
        making?.cancel()
        now.value?.bye()
        now.value = null
        offer.value = null
        id = null
    }

    fun offer(clip: Clip) { offer.value = clip }
    fun answered() { offer.value = null }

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
