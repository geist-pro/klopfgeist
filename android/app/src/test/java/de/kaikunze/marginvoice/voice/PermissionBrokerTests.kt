package de.kaikunze.marginvoice.voice

import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PermissionBrokerTests {
    /** A headset press during the dialog asks again: one dialog, and both callers get its answer. */
    @Test fun twoRequestsShareOneDialog() = runTest {
        val broker = PermissionBroker()
        var dialogs = 0
        broker.attach { dialogs++ }
        val first = async { broker.request() }
        val second = async { broker.request() }
        yield()
        broker.answer(true)
        assertTrue(first.await())
        assertTrue(second.await())
        assertEquals(1, dialogs)
    }

    /** The screen turned (or the theme changed) while the dialog was up: the new Activity delivers the answer. */
    @Test fun theAnswerReachesTheCallerAfterTheActivityWasRecreated() = runTest {
        val broker = PermissionBroker()
        broker.attach { }
        val request = async { broker.request() }
        yield()
        broker.detach()
        broker.attach { }
        broker.answer(true)
        assertTrue(request.await())
    }

    /** Nothing on screen to ask from (the book ended in the background): no, at once, instead of a crash. */
    @Test fun withoutAnActivityTheAnswerIsNo() = runTest {
        val broker = PermissionBroker()
        assertFalse(broker.request())
    }
}
