package org.novrin.remote.net

import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/** Time stands still until a test moves it. */
class HandClock : Clock {
    private class Sleeper(val until: Long, val wake: CancellableContinuation<Unit>)
    private val sleepers = mutableListOf<Sleeper>()
    private var time = 1_000_000L

    override fun now() = synchronized(this) { time }

    override suspend fun sleep(ms: Long): Unit = suspendCancellableCoroutine { wake ->
        val sleeper = Sleeper(now() + ms, wake)
        synchronized(this) { sleepers += sleeper }
        wake.invokeOnCancellation { synchronized(this) { sleepers -= sleeper } }
    }

    fun move(ms: Long) {
        val due = synchronized(this) { time += ms; sleepers.filter { it.until <= time }.also { sleepers -= it.toSet() } }
        due.forEach { it.wake.resume(Unit) }
    }

    /** Waits until somebody sleeps for exactly [ms] from now: only then does moving the clock reach them. */
    fun awaitSleeper(ms: Long) = awaitTrue("a sleeper for $ms ms") { synchronized(this) { sleepers.any { it.until == time + ms } } }
}

/** For what happens on another thread soon. */
fun awaitTrue(what: String, seconds: Int = 5, condition: () -> Boolean) {
    val end = System.nanoTime() + seconds * 1_000_000_000L
    while (!condition()) { check(System.nanoTime() < end) { "waited in vain for $what" }; Thread.sleep(2) }
}
