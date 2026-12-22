package org.novrin.remote.data

import java.io.File
import java.io.FileOutputStream

/** Writes [bytes] to a temporary file beside [file], synced, then renames it over [file]. */
internal fun writeAtomically(file: File, bytes: ByteArray) {
    file.parentFile?.mkdirs()
    val tmp = File(file.parentFile, ".${file.name}.tmp")
    try {
        FileOutputStream(tmp).use { it.write(bytes); it.fd.sync() }
        if (!tmp.renameTo(file)) throw java.io.IOException("could not replace ${file.name}")
    } finally {
        tmp.delete()
    }
}
