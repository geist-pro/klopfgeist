package de.kaikunze.marginvoice.sync

import de.kaikunze.marginvoice.TestLibrary
import de.kaikunze.marginvoice.model.BookStore
import de.kaikunze.marginvoice.model.Library
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class LibrarySyncLocalTests {
    /**
     * A library file that can't be read leaves the library empty. To the sync engine an empty
     * library means every book was deleted here, and it would delete them in the store too.
     */
    @Test fun anUnreadableLibraryIsNotSynced() = runTest {
        val t = TestLibrary()
        val file = File(t.root, "broken.json").also { it.writeText("{ not json") }
        val library = Library(file).apply { load() }
        val local = LibrarySyncLocal(library, BookStore(t.root, library), main = Dispatchers.Unconfined)

        val result = runCatching { local.books() }

        assertTrue("books() must refuse, it returned ${result.getOrNull()}", result.isFailure)
    }
}
