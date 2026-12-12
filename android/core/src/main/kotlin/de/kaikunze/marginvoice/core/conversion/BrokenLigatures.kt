package de.kaikunze.marginvoice.core.conversion

/**
 * Broken ligatures. A PDF font that lost its ToUnicode map gives its ligature glyphs as the ASCII codes of
 * their slots: in ACM's Libertine fi and tt → "!", ff → `"`, fl → "#", ffi → "$", ffl → "%" ("signi!cantly",
 * "e"ects", "#ow", "di$culty"; Mac runs, 2026-11-29). Same rule as the Swift core and doc2audio; the cases
 * are in `spec/vectors/broken-ligatures.json`.
 */
object BrokenLigatures {
    private val guesses = mapOf('!' to listOf("fi", "tt"), '"' to listOf("ff"), '#' to listOf("fl"), '$' to listOf("ffi", "ffl"), '%' to listOf("ffl"))
    /** A letter before and a lowercase letter after, or "!"/"#" at a word start. */
    private val slot = rx("""(?<=[A-Za-zÄÖÜäöüß])[!"#$%](?=[a-zäöüß])|(?<![\w"'!#$%])[!#](?=[a-zäöüß])""")
    private val word = rx("""[A-Za-zÄÖÜäöüß!"#$%]*[A-Za-zÄÖÜäöüß][A-Za-zÄÖÜäöüß!"#$%]*""")
    private val cleanWord = rx("""(?<![!"#$%\w])[A-Za-zÄÖÜäöüß]{3,}(?![!"#$%\w])""")

    /** Fewer slots than this in a text: real punctuation, not a broken font. */
    const val MIN_COUNT = 3

    fun count(s: String): Int = slot.findAll(s).count()

    fun repair(text: String, minCount: Int = MIN_COUNT, isKnown: (String) -> Boolean): String {
        if (count(text) < minCount) return text
        return word.replace(text) { repairWord(it.value, isKnown) }
    }

    /** The first guess that gives a known word; else the first guess, unless the word starts with its slot. */
    private fun repairWord(w: String, isKnown: (String) -> Boolean): String {
        val slots = slot.findAll(w).map { it.range.first }.toList()
        if (slots.isEmpty()) return w
        var choices = listOf(emptyList<String>())
        for (i in slots) choices = choices.flatMap { c -> guesses.getValue(w[i]).map { c + it } }
        val candidates = choices.map { choice ->
            val sb = StringBuilder()
            var last = 0
            for ((i, ligature) in slots.zip(choice)) {
                sb.append(w, last, i).append(ligature)
                last = i + 1
            }
            sb.append(w, last, w.length).toString()
        }
        candidates.firstOrNull { isKnownWord(it, isKnown) }?.let { return it }
        return if (slots[0] > 0) candidates[0] else w
    }

    /** The word, its plural, or its stem without s/es/ed/d/ing/ly is known. */
    private fun isKnownWord(word: String, isKnown: (String) -> Boolean): Boolean {
        val w = word.trim { it in "!\"#$%" }.lowercase()
        val forms = mutableListOf(w, w + "s", w + "es")
        for (suffix in listOf("s", "es", "ed", "d", "ing", "ly")) {
            if (w.endsWith(suffix) && w.length - suffix.length >= 3) forms.add(w.dropLast(suffix.length))
        }
        return forms.any(isKnown)
    }

    /** Lowercase words of 3+ letters that touch no slot character: the document's own vocabulary. */
    fun cleanWords(s: String): Set<String> = cleanWord.findAll(s).map { it.value.lowercase() }.toSet()
}

fun TextCleanup.countBrokenLigatures(s: String): Int = BrokenLigatures.count(s)

fun TextCleanup.repairBrokenLigatures(text: String, minCount: Int = BrokenLigatures.MIN_COUNT, isKnown: (String) -> Boolean): String =
    BrokenLigatures.repair(text, minCount, isKnown)

/**
 * A broken font garbles every fi/ff/fl of a document the same way, so the whole text decides, and words
 * found intact elsewhere in the document count as known, besides [isKnown] (e.g. a spell checker).
 */
fun SourceDocument.repairingBrokenLigatures(isKnown: (String) -> Boolean): SourceDocument {
    val text = plainText
    if (BrokenLigatures.count(text) < BrokenLigatures.MIN_COUNT) return this
    val own = BrokenLigatures.cleanWords(text)
    fun fix(s: String) = BrokenLigatures.repair(s, 1) { it in own || isKnown(it) }
    return SourceDocument(title?.let(::fix), blocks.map { b ->
        when (b) {
            is SourceDocument.Block.Heading -> b.copy(text = fix(b.text))
            is SourceDocument.Block.Paragraph -> b.copy(text = fix(b.text))
            is SourceDocument.Block.ListItem -> b.copy(text = fix(b.text))
            is SourceDocument.Block.Figure -> b.copy(caption = fix(b.caption))
            is SourceDocument.Block.Table -> b.copy(caption = fix(b.caption))
            is SourceDocument.Block.Equation -> b
        }
    })
}
