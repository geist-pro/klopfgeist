package de.kaikunze.marginvoice.core

import de.kaikunze.marginvoice.core.SyncMerge.Action
import kotlinx.serialization.Serializable
import java.io.File
import java.io.InputStream

/**
 * The sync store: a folder somewhere (iCloud Drive, WebDAV) holding
 * `Books/<BOOK-UUID>/…` in the `BookPackage` layout. Paths use `/` and are
 * relative to the store's root.
 */
interface SyncFolder {
    /** A file or folder directly inside a listed folder; `tag` changes whenever its content does (an ETag, size + date). */
    data class Item(val name: String, val isFolder: Boolean, val tag: String)

    /** The items in `path`, or null when the folder does not exist. */
    suspend fun list(path: String): List<Item>?
    suspend fun read(path: String): ByteArray
    /** Copies a remote file to `dest`. */
    suspend fun download(path: String, dest: File)
    /** Writes `path`, creating its folders; replaces a file that is there. */
    suspend fun write(path: String, size: Long, open: () -> InputStream)
    /** Deletes a file or a whole folder; a missing one is fine. */
    suspend fun delete(path: String)
}

/** This device's library as the sync engine sees it. */
interface SyncLocal {
    suspend fun books(): List<PackagedBook>
    suspend fun comments(bookId: String): List<PackagedComment>
    /** The local file of a book-relative path (`book.m4b`, `comments/x.m4a`), if it is there. */
    suspend fun file(bookId: String, path: String): File?
    /** Adds or updates a book; `fetch` copies one of its files from the store into a local file. */
    suspend fun putBook(book: PackagedBook, fetch: suspend (path: String, dest: File) -> Unit)
    suspend fun deleteBook(id: String)
    suspend fun putComment(bookId: String, comment: PackagedComment, fetch: suspend (path: String, dest: File) -> Unit)
    suspend fun deleteComment(bookId: String, id: String)
}

/** What this device knew after its last sync with one store. Saved between syncs. */
@Serializable
data class SyncState(
    val books: Map<String, String> = emptyMap(),
    /** Book id → comment id → hash. */
    val comments: Map<String, Map<String, String>> = emptyMap(),
    /** Store path → tag and JSON as last read, so unchanged files are not read again. */
    val cache: Map<String, Cached> = emptyMap(),
) {
    @Serializable
    data class Cached(val tag: String, val json: String)
}

class SyncEngine(private val folder: SyncFolder, private val local: SyncLocal, private val log: (String) -> Unit = {}) {
    data class Report(val state: SyncState, val uploaded: Int, val downloaded: Int, val deleted: Int)

    private var cache = HashMap<String, SyncState.Cached>()
    private var uploaded = 0
    private var downloaded = 0
    private var deleted = 0
    /** The files next to each readable book.json in the store. */
    private val remoteFiles = HashMap<String, Set<String>>()

    suspend fun sync(state: SyncState): Report {
        cache = HashMap()
        remoteFiles.clear()
        uploaded = 0; downloaded = 0; deleted = 0

        val (remoteBooks, unreadable) = remoteBooks(state)
        val localBooks = local.books().associateBy { it.id.uppercase() }
        val merged = SyncMerge.merge(state.books, localBooks.mapValues { item(it.value) }, remoteBooks.mapValues { item(it.value) }, unreadable)
        val removed = HashSet<String>()
        val base = merged.base.toMutableMap()
        for (action in merged.actions) when (action) {
            is Action.PutRemote -> uploadBook(action.value)
            is Action.PutLocal -> {
                val missing = missingFiles(action.value)
                if (missing.isEmpty()) {
                    local.putBook(action.value) { p, d -> fetch("${bookPath(action.id)}/$p", d) }
                    downloaded++
                } else {
                    // Not in the store yet (an upload under way) or lost there: try again next time, and
                    // let the sync go on. Stopping here would stop every later sync at the same book.
                    log("${action.id}: ${missing.joinToString()} not in the store, the book waits")
                    state.books[action.id]?.let { base[action.id] = it } ?: base.remove(action.id)
                }
            }
            is Action.DeleteRemote -> { folder.delete(bookPath(action.id)); removed.add(action.id); deleted++ }
            is Action.DeleteLocal -> { local.deleteBook(action.id); removed.add(action.id); deleted++ }
        }

        val comments = HashMap<String, Map<String, String>>()
        for (id in base.keys) {
            if (id in removed) continue
            comments[id] = syncComments(id, state.comments[id].orEmpty(), state)
        }
        return Report(SyncState(base, comments, cache), uploaded, downloaded, deleted)
    }

    /** The files of a book from the store that are neither there nor on this device. */
    private suspend fun missingFiles(book: PackagedBook): List<String> {
        val there = remoteFiles[book.id.uppercase()].orEmpty()
        return listOfNotNull(book.audioFile, book.textFile, book.timingFile, book.sourceFile)
            .filter { it !in there && local.file(book.id, it) == null }
    }

    private fun item(b: PackagedBook) = SyncMerge.Item(b, BookPackage.hash(b), BookPackage.date(b.updatedAt))
    private fun item(c: PackagedComment) = SyncMerge.Item(c, BookPackage.hash(c), BookPackage.date(c.updatedAt))

    private fun bookPath(id: String) = "$BOOKS/${id.uppercase()}"

    /** Reads a JSON file of the store, or takes it from the cache when its tag is unchanged. */
    private suspend fun json(path: String, tag: String, state: SyncState): String {
        val known = state.cache[path]
        val s = if (known != null && known.tag == tag) known.json else folder.read(path).decodeToString()
        cache[path] = SyncState.Cached(tag, s)
        return s
    }

    /**
     * The books in the store, and the ids of those that are there but cannot be read: their absence from the
     * first is no deletion. A missing `Books` folder (moved on the server) makes every book known from the
     * last sync unreadable rather than deleted.
     */
    private suspend fun remoteBooks(state: SyncState): Pair<Map<String, PackagedBook>, Set<String>> {
        val result = HashMap<String, PackagedBook>()
        val unreadable = HashSet<String>()
        val dirs = folder.list(BOOKS) ?: run {
            if (state.books.isNotEmpty()) log("the Books folder is missing in the store: nothing is deleted")
            return result to state.books.keys
        }
        for (dir in dirs.filter { it.isFolder }) {
            // a book without book.json is still being uploaded
            val items = folder.list("$BOOKS/${dir.name}").orEmpty()
            val meta = items.firstOrNull { it.name == BookPackage.BOOK_FILE }
            if (meta == null) { unreadable.add(dir.name.uppercase()); continue }
            val book = runCatching { BookPackage.decodeBook(json("$BOOKS/${dir.name}/${meta.name}", meta.tag, state)) }
                .onFailure { log("skipping ${dir.name}: ${it.message}") }.getOrNull()
            if (book == null) { unreadable.add(dir.name.uppercase()); continue }
            result[book.id.uppercase()] = book
            remoteFiles[book.id.uppercase()] = items.filter { !it.isFolder }.map { it.name }.toSet()
        }
        // Most books known from the last sync gone at once: a store that is not all there yet (a folder still
        // filling), not deletions. Taken for deletions they went here, and from here to the other devices.
        val missing = state.books.keys - result.keys - unreadable
        if (missing.size >= 2 && missing.size * 2 > state.books.size) {
            log("the store lists only ${state.books.size - missing.size} of ${state.books.size} books: nothing is deleted")
            unreadable.addAll(missing)
        }
        return result to unreadable
    }

    private suspend fun fetch(path: String, dest: File) {
        folder.download(path, dest)
    }

    /** Files first and `book.json` last, so other devices never see half a book. */
    private suspend fun uploadBook(book: PackagedBook) {
        val base = bookPath(book.id)
        val there = folder.list(base).orEmpty().map { it.name }.toSet()
        for (name in listOfNotNull(book.audioFile, book.textFile, book.timingFile, book.sourceFile)) {
            if (name in there) continue
            val file = local.file(book.id, name) ?: continue
            folder.write("$base/$name", file.length()) { file.inputStream() }
        }
        val json = BookPackage.encode(book).encodeToByteArray()
        folder.write("$base/${BookPackage.BOOK_FILE}", json.size.toLong()) { json.inputStream() }
        uploaded++
    }

    private suspend fun syncComments(bookId: String, base: Map<String, String>, state: SyncState): Map<String, String> {
        val dir = "${bookPath(bookId)}/${BookPackage.COMMENTS_DIR}"
        val found = folder.list(dir)
        val listing = found.orEmpty()
        val names = listing.map { it.name }.toMutableSet()
        val remote = HashMap<String, PackagedComment>()
        // No comments folder: nothing in the store was agreed on, so every comment here is uploaded and none
        // is deleted. Keeping the old agreement instead would delete them here as soon as a new comment
        // brought the folder back ("in the base, unchanged here, gone from the store").
        @Suppress("NAME_SHADOWING")
        val base = if (found == null) emptyMap() else base
        val unreadable = HashSet<String>()
        for (f in listing.filter { !it.isFolder && it.name.endsWith(".json") }) {
            val c = runCatching { BookPackage.decodeComment(json("$dir/${f.name}", f.tag, state)) }
                .onFailure { log("skipping comment ${f.name}: ${it.message}") }.getOrNull()
            if (c == null) { unreadable.add(f.name.removeSuffix(".json").uppercase()); continue }
            remote[c.id.uppercase()] = c
        }
        val localComments = local.comments(bookId).associateBy { it.id.uppercase() }
        val merged = SyncMerge.merge(base, localComments.mapValues { item(it.value) }, remote.mapValues { item(it.value) }, unreadable)
        for (action in merged.actions) when (action) {
            is Action.PutRemote -> {
                val c = action.value
                val audio = c.audioFile
                if (audio != null && audio !in names) {
                    local.file(bookId, "${BookPackage.COMMENTS_DIR}/$audio")?.let { f ->
                        folder.write("$dir/$audio", f.length()) { f.inputStream() }
                        names.add(audio)
                    }
                }
                val json = BookPackage.encode(c).encodeToByteArray()
                folder.write("$dir/${c.id.uppercase()}.json", json.size.toLong()) { json.inputStream() }
                uploaded++
            }
            is Action.PutLocal -> {
                local.putComment(bookId, action.value) { p, d ->
                    // a recording missing in the store: the comment comes without it rather than stopping the sync
                    if (p.removePrefix("${BookPackage.COMMENTS_DIR}/") in names) fetch("${bookPath(bookId)}/$p", d)
                    else log("$bookId: $p is not in the store, the comment comes without its recording")
                }
                downloaded++
            }
            is Action.DeleteRemote -> {
                val c = remote[action.id]
                folder.delete("$dir/${action.id}.json")
                c?.audioFile?.let { folder.delete("$dir/$it") }
                deleted++
            }
            is Action.DeleteLocal -> { local.deleteComment(bookId, action.id); deleted++ }
        }
        return merged.base
    }

    companion object {
        const val BOOKS = "Books"
    }
}
