package org.novrin.remote.data

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/** A non-exportable AES-256 key in the Android Keystore, for GCM with Keystore-chosen IVs. */
class AndroidKeystoreKey(private val alias: String) : KeySource {
    private val store: KeyStore get() = KeyStore.getInstance(PROVIDER).apply { load(null) }

    override fun get(): SecretKey? = store.getKey(alias, null) as? SecretKey

    /** Under one lock for the process, so two first seals cannot each make a key and lose the other's. */
    override fun getOrCreate(): SecretKey = synchronized(CREATE) { get() ?: create() }

    private fun create(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
        init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        generateKey()
    }

    override fun delete() {
        store.deleteEntry(alias)
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        val CREATE = Any()
    }
}
