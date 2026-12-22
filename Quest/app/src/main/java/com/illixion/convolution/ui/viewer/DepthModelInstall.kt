package com.illixion.convolution.ui.viewer

import android.content.Context
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.PhotoDepthUnavailable
import com.illixion.convolution.data.AI3DUnavailable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Downloading and removing the depth model from the viewer. It belongs to the
 * app, not to one viewer, so leaving the viewer doesn't lose the progress. The
 * download itself is [PhotoDepth]'s and shared with whoever else wants it.
 */
internal object DepthModelInstall {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val progress = MutableStateFlow<ModelDownload>(ModelDownload.Idle)
    private val changes = MutableStateFlow(0)
    private var job: Job? = null

    val state = progress.asStateFlow()
    /** Counts downloads and removals, so a screen reads again whether the model is there. */
    val generation = changes.asStateFlow()

    fun download(context: Context) {
        if (job?.isActive == true) return
        progress.value = ModelDownload.Running(null)
        job = scope.launch {
            progress.value = try {
                PhotoDepth.install(context.applicationContext) { progress.value = ModelDownload.Running(it.fraction) }
                ModelDownload.Idle
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (unavailable: PhotoDepthUnavailable) {
                // Removed from somewhere else while downloading: not a failure.
                if (unavailable.reason == AI3DUnavailable.ModelNotInstalled) ModelDownload.Idle
                else ModelDownload.Failed(unavailable.reason)
            } catch (_: Exception) {
                ModelDownload.Failed(AI3DUnavailable.Failed)
            }
            changes.value++
        }
    }

    /** Stops a download and deletes the model and what was built from it. */
    fun remove(context: Context) {
        val running = job
        running?.cancel()
        progress.value = ModelDownload.Idle
        job = scope.launch {
            running?.join()
            PhotoDepth.remove(context.applicationContext)
            changes.value++
        }
    }
}
