package com.illixion.convolution.data

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider

/**
 * The library for a screen. The state lives in the app-scoped [LibraryStore], so
 * downloads and syncing carry on when the window goes away.
 */
class LibraryViewModel(private val store: LibraryStore) : ViewModel(), LibraryApi by store {
    fun playByName(name: String, startOver: Boolean) = store.playByName(name, startOver)

    class Factory(private val store: LibraryStore) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T = LibraryViewModel(store) as T
    }
}

/** Stash pictures for a screen. */
class StashViewModel(val repository: StashRepository) : ViewModel() {
    val stash = repository.stash

    init {
        repository.refresh()
    }

    class Factory(private val repository: StashRepository) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T = StashViewModel(repository) as T
    }
}
