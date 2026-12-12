package de.kaikunze.marginvoice.sync

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import de.kaikunze.marginvoice.core.PackagedBook
import de.kaikunze.marginvoice.core.PackagedComment
import de.kaikunze.marginvoice.core.SyncFolder
import de.kaikunze.marginvoice.core.SyncLocal
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

/** A store whose first listing waits until the test lets it go on. */
private class SlowFolder : SyncFolder {
    val started = CompletableDeferred<Unit>()
    val gate = CompletableDeferred<Unit>()
    val runs = AtomicInteger()
    @Volatile var cancelled = false

    override suspend fun list(path: String): List<SyncFolder.Item>? {
        if (runs.incrementAndGet() == 1) {
            started.complete(Unit)
            try { gate.await() } catch (e: CancellationException) { cancelled = true; throw e }
        }
        return emptyList()
    }
    override suspend fun read(path: String) = ByteArray(0)
    override suspend fun download(path: String, dest: File) {}
    override suspend fun write(path: String, size: Long, open: () -> InputStream) {}
    override suspend fun delete(path: String) {}
}

private object NoBooks : SyncLocal {
    override suspend fun books() = emptyList<PackagedBook>()
    override suspend fun comments(bookId: String) = emptyList<PackagedComment>()
    override suspend fun file(bookId: String, path: String): File? = null
    override suspend fun putBook(book: PackagedBook, fetch: suspend (String, File) -> Unit) {}
    override suspend fun deleteBook(id: String) {}
    override suspend fun putComment(bookId: String, comment: PackagedComment, fetch: suspend (String, File) -> Unit) {}
    override suspend fun deleteComment(bookId: String, id: String) {}
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SyncCenterTests {
    /** Leaving the app asks for a sync every time; one that is under way (an upload) must finish. */
    @Test fun askingAgainDoesNotCancelTheSyncThatIsRunning() = runBlocking {
        val prefs = ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("sync-test", Context.MODE_PRIVATE)
        prefs.edit().putBoolean("sync.enabled", true).putString("sync.server", "cloud.example.org").putString("sync.user", "kai").commit()
        val folder = SlowFolder()
        val scope = CoroutineScope(Dispatchers.Default)
        val state = File(Files.createTempDirectory("sync-center").toFile(), "sync-state.json")
        val center = SyncCenter(prefs, null, state, NoBooks, scope, folder = { _, _, _ -> folder }, password = { "secret" })

        center.syncSoon()
        withTimeout(5_000) { folder.started.await() }
        center.syncSoon()
        delay(200)
        folder.gate.complete(Unit)
        // the second request is not lost: the library may have changed since the first began
        withTimeout(5_000) { while (folder.runs.get() < 2 || center.isSyncing) delay(20) }

        assertFalse("the running sync was cancelled", folder.cancelled)
        assertEquals(null, center.error)
        scope.cancel()
    }
}
