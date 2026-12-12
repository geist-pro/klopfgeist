package de.kaikunze.marginvoice.core

import java.util.Locale

enum class VoiceCommand {
    /**
     * STOP and PAUSE pause the book; COMMENT starts a comment (`ReviewMachine.Settings.stopStartsComment`
     * gives "stop" its old meaning, "pause" always pauses). PLAY plays a paused book but, unlike RESUME,
     * never ends a comment: it is an everyday word in one. DONE saves a comment and leaves the book paused.
     */
    STOP, PAUSE, COMMENT, RESUME, PLAY, DONE, CANCEL, BACK, AGAIN, MARK, FASTER, SLOWER, HELP;

    enum class Language(val code: String) {
        ENGLISH("en"), GERMAN("de");

        /** Region used for speech recognition and voices ("en-US", "de-DE"). */
        val regionIdentifier: String get() = if (this == GERMAN) "de-DE" else "en-US"

        val locale: Locale get() = Locale.forLanguageTag(regionIdentifier)

        val displayName: String get() = if (this == GERMAN) "Deutsch" else "English"

        companion object {
            /** The language of a book's `language` code ("de", "de-DE"); anything else is read as English. */
            fun fromCode(code: String?): Language = if (code?.lowercase()?.startsWith("de") == true) GERMAN else ENGLISH

            /** English or German, whichever the text is closer to. */
            fun detect(text: String): Language = LanguageDetector.detect(text)
        }
    }

    companion object {
        /** Accepted phrases per language, already normalized (`TextSegmentation.normalize`). */
        fun phrases(language: Language): Map<VoiceCommand, List<String>> = when (language) {
            Language.ENGLISH -> linkedMapOf(
                STOP to listOf("stop"),
                PAUSE to listOf("pause"),
                COMMENT to listOf("comment", "note"),
                RESUME to listOf("continue", "go on", "resume"),
                PLAY to listOf("play"),
                DONE to listOf("done"),
                CANCEL to listOf("cancel", "discard", "delete that"),
                BACK to listOf("back", "go back", "rewind"),
                AGAIN to listOf("repeat", "again"),
                MARK to listOf("bookmark", "bookmark this", "bookmark that"),
                FASTER to listOf("faster"),
                SLOWER to listOf("slower"),
                HELP to listOf("help"),
            )
            Language.GERMAN -> linkedMapOf(
                STOP to listOf("stopp", "stop", "anhalten"),
                PAUSE to listOf("pause"),
                COMMENT to listOf("kommentar", "notiz"),
                RESUME to listOf("weiter", "weiter machen", "weitermachen", "fortsetzen"),
                PLAY to listOf("abspielen"),
                DONE to listOf("fertig"),
                CANCEL to listOf("abbrechen", "verwerfen", "loschen"),
                BACK to listOf("zuruck", "zuruckspulen"),
                AGAIN to listOf("nochmal", "noch mal", "wiederholen"),
                MARK to listOf("lesezeichen", "lesezeichen setzen"),
                FASTER to listOf("schneller"),
                SLOWER to listOf("langsamer"),
                HELP to listOf("hilfe"),
            )
        }

        /** What "help" says: the commands that work outside a comment, then those inside one. */
        fun help(language: Language, stopStartsComment: Boolean = false): String = when (language) {
            Language.ENGLISH -> {
                val start = if (stopStartsComment) "Say stop or comment to record a comment, pause to pause" else "Say pause or stop to pause, comment to record a comment"
                "$start, continue to play, bookmark, back, repeat, faster or slower. " +
                    "In a comment, say continue to save it and play on, done to save it and stay paused, bookmark, or cancel to discard it."
            }
            Language.GERMAN -> {
                val start = if (stopStartsComment) "Sagen Sie Stopp oder Kommentar für einen Kommentar, Pause zum Anhalten" else "Sagen Sie Pause oder Stopp zum Anhalten, Kommentar für einen Kommentar"
                "$start, weiter zum Abspielen, Lesezeichen, zurück, nochmal, schneller oder langsamer. " +
                    "In einem Kommentar: weiter speichert und spielt weiter, fertig speichert und hält an, Lesezeichen, oder abbrechen verwirft ihn."
            }
        }

        val fillers = setOf("please", "bitte", "okay", "ok", "uh", "um", "ah", "ahm")

        /**
         * Parses a standalone utterance. Only short utterances that consist of a command
         * phrase (plus fillers like "please") count; anything longer is speech, not a command.
         */
        fun parse(utterance: String, languages: Set<Language>): VoiceCommand? {
            val tokens = TextSegmentation.tokens(utterance).filter { it !in fillers }
            if (tokens.isEmpty() || tokens.size > 2) return null
            val phrase = tokens.joinToString(" ")
            for (language in Language.entries) {
                if (language !in languages) continue
                for ((command, list) in phrases(language)) if (phrase in list) return command
            }
            return null
        }

        /**
         * Removes the "stop" / "comment" that started the comment and was recorded at its beginning: alone, or
         * set off by punctuation ("Stop, uh, so …"), never as the first word of a sentence ("Stop words are …").
         */
        fun strippingLeadingCommand(text: String, languages: Set<Language>): String {
            val words = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
            val first = words.firstOrNull() ?: return text
            val c = parse(first, languages)
            if ((c != VoiceCommand.STOP && c != VoiceCommand.COMMENT) || (words.size > 1 && first.last() !in ",.;:!")) return text
            return words.drop(1).joinToString(" ")
        }

        /**
         * Removes a closing "continue" / "weiter" (or "done", "bookmark", "cancel") that ended the recording
         * and was captured at the end of the comment.
         */
        fun strippingTrailingCommand(text: String, languages: Set<Language>): String {
            val words = text.split(Regex("\\s+")).filter { it.isNotEmpty() }.toMutableList()
            // the recognizer writes a closing "continue" as "Continued." now and then: as a sentence of its own it is the command
            if (Language.ENGLISH in languages && words.isNotEmpty() && TextSegmentation.tokens(words.last()) == listOf("continued") &&
                (words.size == 1 || words[words.size - 2].lastOrNull()?.let { it in ".?!" } == true)
            ) {
                words.removeAt(words.size - 1)
            }
            // up to two closing commands ("bookmark, continue"), and the last of them as often as it was said
            // again: a command that was not taken at first is repeated until it works
            var count = 0
            var last: VoiceCommand? = null
            while (true) {
                var stripped = false
                for (n in listOf(2, 1)) {
                    if (words.size < n) continue
                    val tail = words.takeLast(n).joinToString(" ")
                    val c = parse(tail, languages)
                    if (c != null && c in CommandDetector.Context.recordingCommands && (count < 2 || c == last)) {
                        repeat(n) { words.removeAt(words.size - 1) }
                        stripped = true
                        last = c
                        count++
                        break
                    }
                }
                if (!stripped) return finish(words)
            }
        }

        private fun finish(words: List<String>): String {
            var result = words.joinToString(" ")
            while (result.isNotEmpty() && result.last() in ",;-") result = result.dropLast(1)
            return result.trim { it == ' ' || it == '\t' }
        }
    }
}
