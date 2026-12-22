package org.novrin.remote.core

/** What can go wrong, in words for people ([words]). Always the same few objects, so they compare with `==`. */
sealed class Problem(val words: String) : Exception(words, null, false, false) {
    data object NotReached : Problem("The computer cannot be reached. Is it on, is Novrin Remote running there, and is this device in the same network or in your VPN?")
    data object CutOff : Problem("The connection to the computer was lost.")
    data object OtherCertificate : Problem("Another computer answers at this address, or Novrin Remote was installed there anew. Nothing was sent. If you know why, pair again.")
    data object BadAnswer : Problem("What answers there does not speak like Novrin Remote. Is the address right, and is the app up to date on both sides?")

    /** The computer does not know this device (any more). */
    data object Unauthorized : Problem("This computer does not know this device any more. Pair again.")
    data object WrongCode : Problem("The code is not right. Look at the code on the computer again.")
    data object CodeExpired : Problem("The code is too old. Let the computer show a new one.")
    data object TooManyTries : Problem("Too many wrong codes. Let the computer show a new one.")
    data object NotHomeNetwork : Problem("The computer only answers devices in its own network or in your VPN.")
    data object Busy : Problem("The computer is busy with another device.")
    data object NoScreenPermission : Problem("The computer does not let Novrin Remote see its screen yet. Allow it there in the settings.")
    data object Internal : Problem("Something went wrong on the computer. Try again.")

    data object NotAnAddress : Problem("This is not an address. Type it as the computer shows it, for example 192.168.1.10.")
    data object WrongProof : Problem("The computer could not prove that it is the one that showed the code. Nothing was kept. Pair only in a network that you trust.")
    data object Keystore : Problem("This device could not use its safe place for keys. Try again, or restart the device.")
    data object NotSaved : Problem("This could not be saved. Is there free space on this device?")
    data object TooLong : Problem("This text is too long to send.")

    companion object {
        /** For the `code` of a host's `error`; one that this version does not know is something [Internal]. */
        fun of(code: String?): Problem = when (code) {
            "unauthorized" -> Unauthorized
            "wrong_code" -> WrongCode
            "code_expired" -> CodeExpired
            "too_many_tries" -> TooManyTries
            "not_home_network" -> NotHomeNetwork
            "busy" -> Busy
            "no_screen_permission" -> NoScreenPermission
            else -> Internal
        }
    }
}
