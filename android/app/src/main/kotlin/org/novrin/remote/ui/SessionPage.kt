package org.novrin.remote.ui

import androidx.compose.runtime.Composable

/**
 * The picture of the computer [id], over the whole window. NOT BUILT YET: it only says so.
 * It gets `(application as RemoteApp).parts().session(id, maxSide)`; the back key leaves it already.
 */
@Composable
fun SessionPage(id: String, close: () -> Unit) = NovrinScaffoldWithTitle("Screen", close) {
    Scroll {
        Pane {
            Note("Seeing and controlling a computer is not in this version yet.")
            Chip("Back to my computers", close)
        }
    }
}
