package com.illixion.convolution.ui.shell

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.NavState
import com.illixion.convolution.ui.contracts.Navigation
import com.illixion.convolution.ui.contracts.Page

/** [NavState] as observable state, kept across recreation. */
class ShellNavigation(initial: NavState) : Navigation {
    override var state by mutableStateOf(initial)
        private set

    override fun push(page: Page) { state = state.push(page) }

    override fun back(): Boolean {
        if (!state.canGoBack) return false
        state = state.pop()
        return true
    }

    override fun select(destination: Destination) { state = state.select(destination) }

    override fun popToRoot(destination: Destination) {
        if (destination in state.stacks) state = state.popToRoot(destination)
    }

    companion object {
        val Saver: Saver<ShellNavigation, String> = Saver(
            save = { it.state.encode() },
            restore = { ShellNavigation(NavState.decode(it) ?: NavState.initial()) })
    }
}

@Composable
fun rememberShellNavigation(): ShellNavigation =
    rememberSaveable(saver = ShellNavigation.Saver) { ShellNavigation(NavState.initial()) }
