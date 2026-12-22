package org.novrin.remote.data

import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/** A software AES key standing in for the Android Keystore one in tests. */
class SoftKeys : KeySource {
    var key: SecretKey? = null
    override fun get() = key
    override fun getOrCreate() = key ?: KeyGenerator.getInstance("AES").apply { init(256) }.generateKey().also { key = it }
    override fun delete() { key = null }
}
