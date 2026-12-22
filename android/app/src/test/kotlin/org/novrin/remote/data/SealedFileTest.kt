package org.novrin.remote.data

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.security.KeyStoreException
import java.security.NoSuchAlgorithmException
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import javax.crypto.SecretKey
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.junit.jupiter.api.Assertions.assertArrayEquals

/** SealedFile with a software AES key standing in for the Android Keystore one. */
class SealedFileTest {
    @TempDir lateinit var dir: File

    private val secret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8" // the token of fixtures/pairing.json
    private val material = "PrivateKey = $secret\nAddress = 10.14.0.2/16\n".toByteArray()

    private fun sealedFile(f: File, keys: KeySource) = SealedFile(f, keys, 1)

    @Test
    fun `seals, opens back, and the file never holds the plain bytes`() {
        val keys = SoftKeys()
        val vault = sealedFile(File(dir, "k.bin"), keys)
        assertNull(vault.open())
        assertTrue(vault.seal(material))
        assertArrayEquals(material, vault.open())
        val bytes = Files.readAllBytes(File(dir, "k.bin").toPath())
        assertFalse(String(bytes, Charsets.ISO_8859_1).contains(secret))
        assertFalse(String(bytes, Charsets.ISO_8859_1).contains("10.14.0.2"))
        assertEquals(listOf("k.bin"), dir.list()!!.toList())
    }

    /** A Keystore that fails the way the Android one can: [get] for load, [getOrCreate] for save. */
    private class FailingKeys(private val failure: Exception) : KeySource {
        override fun get(): SecretKey? = throw failure
        override fun getOrCreate(): SecretKey = throw failure
        override fun delete() = Unit
    }

    /** A key the cipher's init fails on with an unchecked ProviderException, as Android Keystore keys can. */
    private class ProviderFailingKey : SecretKey {
        override fun getAlgorithm() = "AES"
        override fun getFormat() = "RAW"
        override fun getEncoded(): ByteArray = throw ProviderException("keystore")
    }

    /** A file sealed with a working key, so only the failing Keystore stands between it and the key. */
    private fun sealed(): File = File(dir, "k.bin").also { assertTrue(sealedFile(it, SoftKeys()).seal(material)) }

    @Test
    fun `open gives nothing when the Keystore throws KeyStoreException`() {
        assertNull(sealedFile(sealed(), FailingKeys(KeyStoreException("x"))).open())
    }

    @Test
    fun `open gives nothing when the Keystore throws IOException`() {
        assertNull(sealedFile(sealed(), FailingKeys(IOException("x"))).open())
    }

    @Test
    fun `open gives nothing when the Keystore throws UnrecoverableKeyException`() {
        assertNull(sealedFile(sealed(), FailingKeys(UnrecoverableKeyException("x"))).open())
    }

    @Test
    fun `open gives nothing when the cipher's init throws ProviderException`() {
        val keys = object : KeySource {
            override fun get(): SecretKey = ProviderFailingKey()
            override fun getOrCreate(): SecretKey = ProviderFailingKey()
            override fun delete() = Unit
        }
        assertNull(sealedFile(sealed(), keys).open())
    }

    @Test
    fun `remove deletes the sealed file even when the Keystore throws`() {
        val f = sealed()
        val keys = object : KeySource {
            override fun get(): SecretKey? = null
            override fun getOrCreate(): SecretKey = throw KeyStoreException("x")
            override fun delete() = throw KeyStoreException("x")
        }
        sealedFile(f, keys).remove()
        assertFalse(f.exists())
    }

    @Test
    fun `seal reports failure when the Keystore cannot make its key`() {
        for (e in listOf(ProviderException("x"), KeyStoreException("x"), NoSuchAlgorithmException("x"))) {
            val vault = sealedFile(File(dir, "k.bin"), FailingKeys(e))
            assertFalse(vault.seal(material), e.toString())
        }
        assertFalse(File(dir, "k.bin").exists())
    }

    @Test
    fun `seal reports failure when the file cannot be written (a full disk)`() {
        val blocked = File(dir, "not-a-dir").apply { writeText("") }
        assertFalse(sealedFile(File(blocked, "k.bin"), SoftKeys()).seal(material))
    }

    @Test
    fun `remove deletes the file and the Keystore key`() {
        val keys = SoftKeys()
        val vault = sealedFile(File(dir, "k.bin"), keys)
        vault.seal(material)
        vault.remove()
        assertFalse(File(dir, "k.bin").exists())
        assertNull(keys.key)
        assertNull(vault.open())
    }

    @Test
    fun `a file the Keystore key cannot open (restored elsewhere, tampered) opens as nothing`() {
        val keys = SoftKeys()
        val vault = sealedFile(File(dir, "k.bin"), keys)
        vault.seal(material)
        keys.key = null
        assertNull(vault.open())
        keys.getOrCreate()
        assertNull(vault.open())
        vault.seal(material)
        val f = File(dir, "k.bin")
        val b = f.readBytes(); b[b.size - 1] = (b[b.size - 1].toInt() xor 1).toByte(); f.writeBytes(b)
        assertNull(vault.open())
        f.writeBytes(byteArrayOf(1, 2))
        assertNull(vault.open())
    }

    @Test
    fun `read tells no file from one that cannot be opened now`() {
        val f = File(dir, "k.bin")
        assertEquals(SealedFile.Opened.Missing, sealedFile(f, SoftKeys()).read())
        sealed()
        assertEquals(SealedFile.Opened.Unreadable, sealedFile(f, FailingKeys(KeyStoreException("x"))).read())
    }

    @Test
    fun `a file sealed under another version opens as nothing`() {
        val keys = SoftKeys()
        val f = File(dir, "k.bin")
        assertTrue(SealedFile(f, keys, 1).seal(material))
        assertNull(SealedFile(f, keys, 2).open())
        assertArrayEquals(material, SealedFile(f, keys, 1).open())
    }
}
