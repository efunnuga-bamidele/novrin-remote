package org.novrin.remote.core

/** What wakes a computer: 6 times FF, then 16 times the hardware address of its network card. */
object MagicPacket {
    val PORTS = listOf(9, 7)

    /** [mac] as in [org.novrin.remote.data.Computer.mac]: `aa:bb:cc:dd:ee:ff`. */
    fun of(mac: String): ByteArray {
        val address = mac.split(':').map { it.toInt(16).toByte() }.toByteArray()
        require(address.size == 6)
        return ByteArray(6) { -1 } + ByteArray(16 * 6) { address[it % 6] }
    }
}
