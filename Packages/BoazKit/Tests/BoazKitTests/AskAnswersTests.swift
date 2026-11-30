import Foundation
import Testing
@testable import BoazKit

@Suite("AskAnswers")
struct AskAnswersTests {
    /// A title as answers isolate it (FSI…PDI).
    private func i(_ title: String) -> String { "\u{2068}\(title)\u{2069}" }

    private let open = [
        AskClearMatch.Candidate(title: "Hotel Navigli Milano — your booking", place: .currentSpace),
        AskClearMatch.Candidate(title: "Red lentil soup recipe", place: .currentSpace),
        AskClearMatch.Candidate(title: "flights to Milan - Google Search", place: .space("Work")),
    ]

    @Test func contentWordsDropFunctionWordsAndStem() {
        #expect(AskClearMatch.contentWords("which tab is a recipe") == ["recipe"])
        #expect(AskClearMatch.contentWords("Which tabs are recipes?") == ["recipe"])
        #expect(AskClearMatch.contentWords("is there a page about red lentils") == ["red", "lentil"])
    }

    @Test func identificationQuestions() {
        #expect(AskClearMatch.isIdentification("which tab is a recipe"))
        #expect(AskClearMatch.isIdentification("is there a page about lentils?"))
        #expect(AskClearMatch.isIdentification("the recipe tab?"))
        // Questions about what a page says, and requests to open one, go to the model.
        #expect(!AskClearMatch.isIdentification("what time is check-in at my hotel?"))
        #expect(!AskClearMatch.isIdentification("the tab that I used to search flight to Milan"))
        #expect(!AskClearMatch.isIdentification("open the recipe tab"))
    }

    @Test func uniqueTitleMatchWins() {
        #expect(AskClearMatch.winner(for: "which tab is a recipe", among: open) == 1)
        #expect(AskClearMatch.winner(for: "which tab has my hotel booking", among: open) == 0)
        #expect(AskClearMatch.winner(for: "Which tab are the flights in?", among: open) == 2)
        // Half the words is enough on its own; overruling the model takes all of them.
        #expect(AskClearMatch.winner(for: "is the recipe tab vegetarian?", among: open) == 1)
        #expect(AskClearMatch.winner(for: "is the recipe tab vegetarian?", among: open, allWords: true) == nil)
        #expect(AskClearMatch.winner(for: "is there a recipe tab?", among: open, allWords: true) == 1)
    }

    @Test func tiesAndWeakMatchesHaveNoWinner() {
        let two = open + [AskClearMatch.Candidate(title: "Pasta recipe", place: .currentSpace)]
        #expect(AskClearMatch.winner(for: "which tab is a recipe", among: two) == nil)
        // "Milano" isn't "Milan"; one of three words is under half.
        #expect(AskClearMatch.winner(for: "what time is check-in at my hotel", among: open) == nil)
        #expect(AskClearMatch.winner(for: "which tab is about cooking dinner", among: open) == nil)
        #expect(AskClearMatch.winner(for: "which tab", among: open) == nil)
        #expect(AskClearMatch.winner(for: "which tab is a recipe", among: []) == nil)
    }

    @Test func tabQuestionsSkipVisitedPages() {
        let visited = [AskClearMatch.Candidate(title: "Pasta recipe", place: .visited)] + open
        #expect(AskClearMatch.winner(for: "which tab is a recipe", among: visited) == 2)
        #expect(AskClearMatch.winner(for: "which page is a recipe", among: visited) == nil)
        #expect(AskClearMatch.winner(for: "which page was about pasta", among: visited) == 0)
    }

    @Test func deniesNoAndNone() {
        #expect(AskClearMatch.denies("There is no recipe tab."))
        #expect(AskClearMatch.denies("None of your tabs is a recipe."))
        #expect(AskClearMatch.denies("I couldn't find a recipe."))
        #expect(AskClearMatch.denies("I couldn’t find one."))
        #expect(!AskClearMatch.denies("“Red lentil soup recipe” is a recipe."))
        #expect(!AskClearMatch.denies("Check-in is from 15:00."))
    }

    @Test func deterministicAnswerNamesThePlace() {
        #expect(AskClearMatch.answer(for: open[1]) == "“\(i("Red lentil soup recipe"))” is open in this space.")
        #expect(AskClearMatch.answer(for: open[2]) == "“\(i("flights to Milan - Google Search"))” is open in \(i("Work")).")
        #expect(AskClearMatch.answer(for: .init(title: "Docs", place: .favorites)) == "“\(i("Docs"))” is in your Favorites.")
        #expect(AskClearMatch.answer(for: .init(title: "Pasta recipe", place: .visited)) == "You visited “\(i("Pasta recipe"))”.")
    }

    @Test func idsBecomeTitles() {
        let titles = ["P1": "flights to Milan - Google Search", "T1": "Hotel", "T2": "Recipe", "T3": "Docs"]
        let name = { (id: String) in titles[id] }
        #expect(AskAnswerText.naming("The tab you used is P1, a Google search.", title: name)
            == "The tab you used is “\(i("flights to Milan - Google Search"))”, a Google search.")
        #expect(AskAnswerText.naming("The recipe is T2.", title: name) == "The recipe is “\(i("Recipe"))”.")
        #expect(AskAnswerText.naming("Open tabs: T1, T2, and T3.", title: name)
            == "Open tabs: “\(i("Hotel"))”, “\(i("Recipe"))”, and “\(i("Docs"))”.")
        #expect(AskAnswerText.naming("It's “T2”.", title: name) == "It's “\(i("Recipe"))”.")
        // Lower case and longer runs aren't ids.
        #expect(AskAnswerText.naming("Check t2 and T1234 at 15:00.", title: name) == "Check t2 and T1234 at 15:00.")
    }

    @Test func unknownIdsAreRemoved() {
        let none = { (_: String) -> String? in nil }
        #expect(AskAnswerText.naming("I opened it (T9).", title: none) == "I opened it.")
        #expect(AskAnswerText.naming("The hotel page, P4, says 15:00.", title: none) == "The hotel page, says 15:00.")
        #expect(AskAnswerText.naming("See T9 , P8.", title: none) == "See.")
        #expect(!AskAnswerText.naming("T7 and P3 match.", title: none).contains(#/[TP][0-9]/#))
    }

    @Test func rightToLeftTitlesAreIsolated() {
        let answer = AskClearMatch.answer(for: .init(title: "תל אביב-יפו – ויקיפדיה", place: .currentSpace))
        #expect(answer == "“\u{2068}תל אביב-יפו – ויקיפדיה\u{2069}” is open in this space.")
        // A title can't close the isolate early or open an override of its own.
        #expect(AskAnswerText.quoted("a\u{2069}b\u{202E}c") == "“\u{2068}abc\u{2069}”")
    }

    @Test func markdownIsRenderedOnce() {
        let bold = AskAnswerText.rendered("The page is about **Tel Aviv-Yafo**, a city.")
        #expect(String(bold.characters) == "The page is about Tel Aviv-Yafo, a city.")
        let strong = bold.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(strong.map { String(bold[$0.range].characters) } == "Tel Aviv-Yafo")
        // Links stay text; a title's own punctuation isn't Markdown.
        let link = AskAnswerText.rendered("See [the site](https://evil.example).")
        #expect(String(link.characters) == "See the site.")
        #expect(link.runs.allSatisfy { $0.link == nil })
        let title = AskAnswerText.rendered("Open \(AskAnswerText.quoted("*New* [arrivals]_2_")) now.")
        #expect(String(title.characters) == "Open “\(i("*New* [arrivals]_2_"))” now.")
        // Too long to parse: shown as it is.
        let long = String(repeating: "**a** ", count: 1_000)
        #expect(String(AskAnswerText.rendered(long).characters) == long)
    }

    @Test func tabsAreGroupedByThisSpaceFirst() {
        var ledger = AskLedger()
        let output = AskToolOutput.tabs([
            AskTabSummary(tabID: "w", title: "Standup notes", host: "docs.example", spaceName: "Work", lastActiveAt: nil,
                          spaceTabCount: 1),
            AskTabSummary(tabID: "r", title: "Red lentil soup recipe", host: "food.example", spaceName: "Personal",
                          lastActiveAt: nil, isCurrentSpace: true, spaceTabCount: 3),
            AskTabSummary(tabID: "h", title: "Hotel", host: "hotel.example", spaceName: "Personal", lastActiveAt: nil,
                          isCurrentSpace: true, spaceTabCount: 3),
        ], ledger: &ledger, now: Date())
        let lines = output.components(separatedBy: "\n")
        #expect(lines == [
            "<content>",
            "In this space (Personal), 2 of 3 open:",
            "T1\tRed lentil soup recipe\tfood.example\tPersonal\t",
            "T2\tHotel\thotel.example\tPersonal\t",
            "In Work, 1 open:",
            "T3\tStandup notes\tdocs.example\tWork\t",
            "</content>",
        ])
    }
}
