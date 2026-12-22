package org.novrin.remote.ui

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.novrin.remote.core.KeyNames
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class TypingTest {
    private val done = mutableListOf<String>()
    private val typing = Typing({ name, down -> done += (if (down) "+" else "-") + name }, { done += it }).apply { mayControl = true }

    @Test fun `a long text goes in pieces and lines not faster than a host takes them`(): Unit = runTest {
        backgroundScope.launch { typing.run() }
        typing.keys.type("👋".repeat(1500))
        runCurrent()
        assertEquals(listOf(1000, 500), done.map { it.codePointCount(0, it.length) })
        done.clear()
        typing.keys.type("a\n".repeat(200))
        runCurrent()
        assertTrue("${done.size} at once", done.size <= Typing.MANY)
        advanceTimeBy(1000)
        assertTrue("${done.size} in a second", done.size in 200..400)
        advanceTimeBy(5000)
        assertEquals(List(200) { listOf("a", "+Enter", "-Enter") }.flatten(), done)
        assertFalse(typing.lost)
    }

    @Test fun `text that cannot be sent any more is said`(): Unit {
        typing.keys.toggle(KeyNames.ALT)
        typing.keys.press(KeyNames.TAB)
        typing.reset()
        assertFalse("keys are not worth a word", typing.lost)
        typing.keys.type("half")
        typing.mayControl = false
        assertTrue(typing.lost)
        typing.lost = false
        typing.keys.type("late")
        assertTrue(typing.lost)
    }
}
