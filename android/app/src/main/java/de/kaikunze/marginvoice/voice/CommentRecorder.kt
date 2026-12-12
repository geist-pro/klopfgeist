package de.kaikunze.marginvoice.voice

import de.kaikunze.marginvoice.audio.AacEncoder
import kotlinx.coroutines.CompletableDeferred
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Writes microphone audio to an AAC `.m4a` while a comment is being recorded.
 * `write` is called on the microphone thread; all methods are synchronized.
 *
 * Stopping answers at once with the duration (the samples written); finishing the
 * file (draining the encoder, writing the container: up to a few seconds) happens on
 * a thread of its own. Whoever reads the file calls [awaitFinished] first.
 */
class CommentRecorder {
    private var encoder: AacEncoder? = null
    private var file: File? = null
    private var frames = 0L
    private var sampleRate = 16_000
    private var failure: Exception? = null
    /** The same audio as plain PCM, readable after the app was killed mid-comment ([BookStore.recoverRecordings]). */
    private var journal: java.io.OutputStream? = null
    private val finisher = Executors.newSingleThreadExecutor { Thread(it, "comment-file").apply { isDaemon = true } }
    private val finishing = ConcurrentHashMap<String, CompletableDeferred<Unit>>()

    /** The file could not be finished (after `stop` had answered). */
    var onFinishFailed: (File, Exception) -> Unit = { _, _ -> }

    /** Writing failed mid-comment; called on the microphone thread, once per recording. */
    var onWriteFailed: (Exception) -> Unit = { }

    @get:Synchronized
    val isRecording: Boolean get() = encoder != null

    @Synchronized
    fun start(file: File, sampleRate: Int) {
        stop()
        encoder = AacEncoder(file, sampleRate, bitRate = 48_000)
        // without a journal the recording still works, it just cannot be recovered after a kill
        journal = runCatching {
            val j = journalFile(file)
            writeJournalHeader(j, sampleRate)
            java.io.FileOutputStream(j, true)
        }.getOrNull()
        this.file = file
        frames = 0
        failure = null
        this.sampleRate = sampleRate
    }

    /** Mono float samples, -1...1. */
    @Synchronized
    fun write(samples: FloatArray, count: Int) {
        val e = encoder ?: return
        try {
            val pcm = ShortArray(count) { (samples[it].coerceIn(-1f, 1f) * 32767).toInt().toShort() }
            e.write(pcm)
            journal?.let { j ->
                val bytes = java.nio.ByteBuffer.allocate(pcm.size * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                bytes.asShortBuffer().put(pcm)
                runCatching { j.write(bytes.array()) }
            }
            frames = e.frames
        } catch (ex: Exception) {
            failure = ex
            encoder = null
            finish(e)
            // said now, so the comment ends instead of recording into nothing until "continue"
            onWriteFailed(ex)
        }
    }

    /**
     * Ends the recording and returns the recorded duration in seconds, and the write
     * error if the recording stopped early (what was written up to then is kept).
     * The file is complete once [awaitFinished] returns.
     */
    @Synchronized
    fun stop(): Pair<Double, Exception?> {
        runCatching { journal?.close() }
        journal = null
        encoder?.let(::finish)
        encoder = null
        return frames.toDouble() / sampleRate to failure
    }

    private fun finish(e: AacEncoder) {
        val f = file ?: return
        val done = CompletableDeferred<Unit>()
        finishing[f.path] = done
        finisher.execute {
            try {
                e.close()
                // the recording is finished: the journal is only for one that was not
                journalFile(f).delete()
            } catch (ex: Exception) {
                onFinishFailed(f, ex)
            } finally {
                finishing.remove(f.path, done)
                done.complete(Unit)
            }
        }
    }

    companion object {
        fun journalFile(recording: File) = File(recording.path + ".journal.pcm")

        /** The journal starts with its sample rate (4 bytes, little-endian); 16-bit little-endian samples follow. */
        fun writeJournalHeader(journal: File, sampleRate: Int) {
            journal.writeBytes(java.nio.ByteBuffer.allocate(4).order(java.nio.ByteOrder.LITTLE_ENDIAN).putInt(sampleRate).array())
        }

        /** The samples and sample rate of a journal, or null when it holds none. */
        fun readJournal(journal: File): Pair<ShortArray, Int>? {
            val bytes = runCatching { journal.readBytes() }.getOrNull() ?: return null
            if (bytes.size < 6) return null
            val buffer = java.nio.ByteBuffer.wrap(bytes).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            val rate = buffer.int
            val samples = ShortArray((bytes.size - 4) / 2)
            buffer.asShortBuffer().get(samples)
            return samples to rate
        }
    }

    /** Returns when the recording in `file` is complete on disk (at once for any other file). */
    suspend fun awaitFinished(file: File) {
        finishing[file.path]?.await()
    }
}
