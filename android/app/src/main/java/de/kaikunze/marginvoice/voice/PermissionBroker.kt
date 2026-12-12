package de.kaikunze.marginvoice.voice

import kotlinx.coroutines.CompletableDeferred

/**
 * Asks for the microphone from whichever Activity is on screen. The pending answer lives here, in the app,
 * not in an Activity: one that is recreated while the dialog is up (a rotation, a theme change) delivers
 * the answer to the same caller, a second request while the dialog is up waits for the same answer, and
 * with no Activity on screen the answer is no instead of a launch that throws.
 */
class PermissionBroker {
    private var launch: (() -> Unit)? = null
    private var pending: CompletableDeferred<Boolean>? = null

    /** The started Activity: how to show the dialog. */
    fun attach(launch: () -> Unit) { this.launch = launch }

    fun detach() { launch = null }

    suspend fun request(): Boolean {
        pending?.let { return it.await() }
        val show = launch ?: return false
        val answer = CompletableDeferred<Boolean>()
        pending = answer
        try {
            show()
        } catch (e: IllegalStateException) {
            // the Activity was already going away
            pending = null
            return false
        }
        return answer.await()
    }

    /** The dialog's result, from whichever Activity received it. */
    fun answer(granted: Boolean) {
        val answer = pending ?: return
        pending = null
        answer.complete(granted)
    }
}
