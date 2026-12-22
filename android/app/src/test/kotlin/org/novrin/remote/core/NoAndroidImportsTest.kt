package org.novrin.remote.core

import java.io.File
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** The core stays plain Kotlin, so every rule runs as a JVM unit test. */
class NoAndroidImportsTest {
    private val androidReference = Regex("""(^|[^\w.])(androidx?|com\.android|dalvik)\.\w""")

    @Test
    fun `the core sources use no Android types`() {
        val dir = File(System.getProperty("novrin.coreSources") ?: error("novrin.coreSources is not set"))
        val sources = dir.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()
        assertTrue(sources.isNotEmpty(), "expected the core sources in $dir, found ${sources.size}")
        val offending = sources.flatMap { file ->
            file.readLines().mapIndexedNotNull { i, line ->
                val code = line.substringBefore("//")
                if (androidReference.containsMatchIn(code)) "${file.name}:${i + 1}: ${line.trim()}" else null
            }
        }
        assertEquals(emptyList<String>(), offending)
    }
}
