package org.novrin.remote.core

import kotlin.math.abs
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Reading JSON from elsewhere, as in Novrin Home. A value that is null, missing or of a kind this version does not
// understand is null: "not known". Entries of a list that cannot be understood are left out.

internal fun parseObject(text: String): JsonObject = try {
    if (isTooDeep(text)) null else Json.parseToJsonElement(text) as? JsonObject
} catch (_: SerializationException) {
    null
} ?: throw Problem.BadAnswer

/** Thousands of nested lists would overflow the parser's stack and stop the app. */
private fun isTooDeep(text: String): Boolean {
    var depth = 0
    var quoted = false
    var i = 0
    while (i < text.length) {
        when (text[i]) {
            '\\' -> i++
            '"' -> quoted = !quoted
            '[', '{' -> if (!quoted && ++depth > 50) return true
            ']', '}' -> if (!quoted) depth--
        }
        i++
    }
    return false
}

private fun JsonElement?.plain(): JsonPrimitive? = (this as? JsonPrimitive)?.takeIf { it !is JsonNull }
private fun JsonElement?.text(): String? = plain()?.takeIf { it.isString }?.content
internal fun JsonObject.whole(key: String): Long? =
    this[key].plain()?.takeIf { !it.isString }?.content?.toDoubleOrNull()?.takeIf { it % 1.0 == 0.0 && abs(it) < 9e15 }?.toLong()
internal fun JsonObject.text(key: String): String? = this[key].text()
internal fun JsonObject.flag(key: String): Boolean? = this[key].plain()?.takeIf { !it.isString }?.content?.toBooleanStrictOrNull()
internal fun JsonObject.texts(key: String): List<String> = (this[key] as? JsonArray).orEmpty().mapNotNull { it.text() }
internal fun <T : Any> JsonObject.each(key: String, make: (JsonObject) -> T?): List<T> =
    (this[key] as? JsonArray).orEmpty().mapNotNull { e -> (e as? JsonObject)?.let(make) }
