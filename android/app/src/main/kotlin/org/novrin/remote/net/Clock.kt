package org.novrin.remote.net

import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.novrin.remote.core.Problem

/** Milliseconds that only go forward. Tests move them by hand. */
interface Clock {
    fun now(): Long
    suspend fun sleep(ms: Long)

    object System : Clock {
        override fun now() = java.lang.System.nanoTime() / 1_000_000
        override suspend fun sleep(ms: Long) = delay(ms)
    }
}

/** [Problem.NotReached] when [block] takes longer; [block] is cancelled then. */
internal suspend fun <T> Clock.within(ms: Long, block: suspend () -> T): T = coroutineScope {
    val alarm = launch { sleep(ms); throw Problem.NotReached }
    block().also { alarm.cancel() }
}
