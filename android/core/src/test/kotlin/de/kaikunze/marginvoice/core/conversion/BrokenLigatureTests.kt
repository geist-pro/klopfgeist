package de.kaikunze.marginvoice.core.conversion

import de.kaikunze.marginvoice.core.SpecVectors
import kotlinx.serialization.Serializable
import org.junit.Assert.assertEquals
import org.junit.Test

/** Runs `spec/vectors/broken-ligatures.json`; the Swift core and doc2audio run the same file. */
class BrokenLigatureTests {
    @Serializable data class Case(val name: String, val text: String, val known: List<String>, val minCount: Int? = null, val expected: String)
    @Serializable data class VectorFile(val cases: List<Case>)

    @Test fun conformsToTheVectors() {
        val cases = SpecVectors.load("broken-ligatures", VectorFile.serializer()).cases
        check(cases.size >= 8)
        val failures = cases.mapNotNull { c ->
            val known = c.known.map { it.lowercase() }.toSet()
            val actual = TextCleanup.repairBrokenLigatures(c.text, c.minCount ?: 3) { it in known }
            if (actual == c.expected) null else "${c.name}:\n  expected ${c.expected}\n  actual   $actual"
        }
        SpecVectors.report("broken-ligatures", cases.size, failures)
    }

    @Test fun aDocumentIsRepairedAsAWhole() {
        val doc = SourceDocument("The #ow of A!ention", listOf(
            SourceDocument.Block.Heading("Signi!cant E\"ects", 1),
            SourceDocument.Block.Paragraph("Attention and flow are what we study."),
            SourceDocument.Block.Paragraph("a speci!c case"),
            SourceDocument.Block.Figure("1", "Di\"erent pa!erns"),
        ))
        val fixed = doc.repairingBrokenLigatures { it == "patterns" }
        assertEquals("The flow of Attention", fixed.title)
        assertEquals(listOf(
            SourceDocument.Block.Heading("Significant Effects", 1),
            SourceDocument.Block.Paragraph("Attention and flow are what we study."),
            SourceDocument.Block.Paragraph("a specific case"),
            SourceDocument.Block.Figure("1", "Different patterns"),
        ), fixed.blocks)
    }

    @Test fun aCleanDocumentIsUntouched() {
        val doc = SourceDocument("Hello!", listOf(SourceDocument.Block.Paragraph("Wow!great \"quotes\" and #tags.")))
        assertEquals(doc, doc.repairingBrokenLigatures { true })
    }
}
