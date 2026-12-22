package org.novrin.remote.data

import java.io.File
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The AES key that seals a [SealedFile]: the Android Keystore one on the phone ([AndroidKeystoreKey]). */
interface KeySource {
    fun get(): SecretKey?
    fun getOrCreate(): SecretKey
    fun delete()
}

/**
 * Secret bytes sealed with AES-256-GCM under a [KeySource] key into one app-private file: the
 * [version] byte, the 12-byte IV, ciphertext and 16-byte tag. Nothing here logs or shows the
 * bytes. [read] tells no file ([Opened.Missing]) from a file that cannot be opened now
 * ([Opened.Unreadable]: a Keystore that throws, tampering, another version), so a caller never
 * mistakes one it cannot read for an empty one and seals over it. A file whose Keystore key is gone
 * altogether can never be opened again: it counts as missing. Calls do file I/O: keep them off the
 * main thread.
 */
class SealedFile(private val file: File, private val keys: KeySource, private val version: Byte) {
    private companion object {
        const val IV_BYTES = 12
        const val TAG_BITS = 128
        const val TRANSFORMATION = "AES/GCM/NoPadding"
    }

    /**
     * Seals and writes [plain]; false when that fails (the Keystore cannot make or use its key, the
     * disk is full).
     */
    fun seal(plain: ByteArray): Boolean = try {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, keys.getOrCreate()) // the provider picks a fresh IV
        val iv = cipher.iv
        check(iv.size == IV_BYTES)
        writeAtomically(file, byteArrayOf(version) + iv + cipher.doFinal(plain))
        true
    } catch (_: Exception) {
        // Keystore and JCE failures are not all GeneralSecurityException (ProviderException, IOException).
        false
    }

    sealed interface Opened {
        /** No file, or one no Keystore key exists for any more. */
        data object Missing : Opened
        /** A file that is there but cannot be opened now; it is left as it is. */
        data object Unreadable : Opened
        class Bytes(val bytes: ByteArray) : Opened
    }

    /** The bytes, or why there are none: any failure, the Keystore's included, is [Opened.Unreadable]. */
    fun read(): Opened = try {
        if (file.exists()) decrypt() else Opened.Missing
    } catch (_: Exception) {
        Opened.Unreadable
    }

    /** The bytes, or null for no file or one that cannot be opened. */
    fun open(): ByteArray? = (read() as? Opened.Bytes)?.bytes

    private fun decrypt(): Opened {
        val secret = keys.get() ?: return Opened.Missing
        val bytes = file.readBytes()
        if (bytes.size < 1 + IV_BYTES + TAG_BITS / 8 || bytes[0] != version) return Opened.Unreadable
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(TAG_BITS, bytes, 1, IV_BYTES))
        return Opened.Bytes(cipher.doFinal(bytes, 1 + IV_BYTES, bytes.size - 1 - IV_BYTES))
    }

    /** The file and the Keystore key both go: the file first, so a Keystore that throws on delete still leaves nothing usable. */
    fun remove() {
        file.delete()
        try {
            keys.delete()
        } catch (_: Exception) {
            // The Keystore entry stays; without the sealed file it decrypts nothing.
        }
    }
}
