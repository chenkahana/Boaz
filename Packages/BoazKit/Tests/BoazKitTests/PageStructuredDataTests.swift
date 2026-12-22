import Foundation
import Testing
@testable import BoazKit

@Suite("PageStructuredData")
struct PageStructuredDataTests {
    /// As recipe plugins write it: the recipe inside a graph, with the page and its author.
    private let soup = """
        {"@context": "https://schema.org/", "@graph": [
          {"@type": "WebPage", "name": "Red Lentil Soup Recipe - Love and Lemons"},
          {"@type": ["Recipe"], "name": "Red Lentil\\n Soup", "prepTime": "PT10M", "cookTime": "PT40M",
           "totalTime": "PT50M", "author": {"@type": "Person", "name": "Jeanine"}}]}
        """
    private let line = "Recipe: Red Lentil Soup. Prep time: 10 minutes. Cook time: 40 minutes. Total time: 50 minutes."

    @Test func recipeTimesBecomeALine() {
        #expect(PageStructuredData.recipeLine(jsonLD: [soup]) == line)
        // Written twice, by the theme and a plugin.
        #expect(PageStructuredData.recipeLine(jsonLD: [soup, "[\(soup)]"]) == line)
        for scheme in ["http", "https"] {
            let full = soup.replacingOccurrences(of: "\"Recipe\"", with: "\"\(scheme)://schema.org/Recipe\"")
            #expect(PageStructuredData.recipeLine(jsonLD: [full]) == line)
        }
        #expect(PageStructuredData.text("Simmer for 30 minutes.", jsonLD: [soup]) == "\(line)\nSimmer for 30 minutes.")
    }

    @Test func pagesWithoutOneClearRecipeAreLeftAlone() {
        let other = soup.replacingOccurrences(of: "PT50M", with: "PT1H15M")
        for blocks in [[], ["not json"], [#"{"@type": "Article", "totalTime": "PT5M"}"#],
                       [#"{"@type": "Recipe", "name": "Bread"}"#], [#"{"@type": "Recipe", "totalTime": "PT0M"}"#],
                       [soup, other]] {
            #expect(PageStructuredData.text("Text", jsonLD: blocks) == "Text", "\(blocks)")
        }
    }

    @Test func durations() {
        for (iso, text) in ["PT50M": "50 minutes", "PT1H15M": "1 hour 15 minutes", "PT60M": "1 hour",
                            "PT3H7M": "3 hours 7 minutes", "P0DT0H50M": "50 minutes", "P1DT1M": "24 hours 1 minute",
                            "PT5M30S": "5 minutes"] {
            #expect(PageStructuredData.duration(iso) == text, "\(iso)")
        }
        for iso in ["", "PT", "PT0M", "50 minutes", "PT99999999999999999999H"] { #expect(PageStructuredData.duration(iso) == nil) }
    }

    /// The question's words sit far from the top of the page; the times still reach the listing, whole.
    @Test func recipeTimesReachThePromptIntact() async throws {
        let body = String(repeating: "Our kitchen loves the seasons and everything they bring. ", count: 40)
            + "How long does the red lentil soup keep? Leftovers take well to the freezer. "
            + String(repeating: "Our kitchen loves the seasons and everything they bring. ", count: 40)
        let page = PageMemory(id: "m", profileID: "p", spaceID: nil, url: URL(string: "https://food.example/soup")!,
                              host: "food.example", title: "Red Lentil Soup",
                              text: PageStructuredData.text(body, jsonLD: [soup]), contentHash: "", language: nil, vector: nil,
                              capturedAt: .now, lastVisitedAt: .now)
        let snippet = PageMemoryRetrieval.snippet(for: page, terms: PageMemoryRetrieval.terms(from: "how long does the red lentil soup take?"))
        #expect(snippet.hasPrefix(line))
        #expect(snippet.contains("How long does the red lentil soup keep?"))
        var ledger = AskLedger()
        let listing = AskToolOutput.tabs([AskTabSummary(tabID: "t", title: page.title, host: page.host, spaceName: "Home",
                                                        lastActiveAt: nil, snippet: snippet)], ledger: &ledger, now: .now)
        #expect(listing.contains(snippet))
        #expect(AskGrounding.isGrounded("It takes 50 minutes.", in: [listing]))
        #expect(!AskGrounding.isGrounded("It takes 1 h 15 min.", in: [listing]))
        #expect(AskGrounding.cited(by: "It takes 50 minutes.", in: [listing]) == ["T1"])
    }

    // MARK: Cuts

    @Test func textIsCutBetweenWords() {
        let text = "You need flour, water, a sourdough starter and levain."
        for limit in 20..<text.count {
            let cut = text.clipped(to: limit)
            #expect(cut.count <= limit && cut.hasSuffix("…"))
            #expect(text.hasPrefix(cut.dropLast()) && !text.dropFirst(cut.count - 1).first!.isLetter, "\(cut)")
        }
        #expect(text.clipped(to: text.count) == text)
        // Nothing to cut at: cut where it is, not back to a space far behind.
        #expect("a \(String(repeating: "酵", count: 90))".clipped(to: 50).count == 50)
    }

    @Test func snippetsAndCarriedAnswersHoldWholeWords() {
        let words = (0..<400).map { "word\($0)x" }
        for index in [0, 57, 200, 399] {
            let page = PageMemory(id: "m", profileID: "p", spaceID: nil, url: URL(string: "https://a.example")!, host: "a.example",
                                  title: "", text: words.joined(separator: " "), contentHash: "", language: nil,
                                  vector: nil, capturedAt: .now, lastVisitedAt: .now)
            let snippet = PageMemoryRetrieval.snippet(for: page, terms: [words[index]])
            #expect(snippet.contains(words[index]))
            #expect(snippet.split(separator: " ").allSatisfy { words.contains(String($0)) }, "\(snippet)")
        }
        // A sentence the passage can't hold whole is left out, unless a word asked about is in it.
        let history = "It was the standard method of breadmaking for most of human history. "
        let page = PageMemory(id: "m", profileID: "p", spaceID: nil, url: URL(string: "https://a.example")!, host: "a.example",
                              title: "", text: "Sourdough is ancient. " + String(repeating: history, count: 9),
                              contentHash: "", language: nil, vector: nil, capturedAt: .now, lastVisitedAt: .now)
        #expect(PageMemoryRetrieval.snippet(for: page, terms: ["ancient"]).hasSuffix("human history."))
        let long = words.joined(separator: " ")
        let carried = AskCarryOver.replay([.init(question: "what is it?", answer: long)])[0].response
        #expect(carried.hasSuffix("x…") && carried.count <= AskCarryOver.maxAnswerLength)
        #expect(AskClearMatch.shortTitle(long).hasSuffix("x…"))
    }
}
