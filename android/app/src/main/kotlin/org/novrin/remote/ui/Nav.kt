package org.novrin.remote.ui

import androidx.compose.runtime.saveable.listSaver

enum class Page { Computers, Add, PairAgain, Settings, Session }

/** Where people are. Everything lies directly on top of the list of computers; [id] is the computer that the page is about. */
data class Nav(val page: Page = Page.Computers, val id: String? = null) {
    companion object {
        val Saver = listSaver<Nav, String>(
            save = { listOf(it.page.name, it.id.orEmpty()) },
            restore = { (page, id) -> Nav(Page.entries.find { it.name == page } ?: Page.Computers, id.ifEmpty { null }) },
        )
    }
}

/** Whether two cards stand side by side. Large letters need more room. */
fun hasTwoColumns(widthDp: Float, fontScale: Float) = widthDp / fontScale >= 640
