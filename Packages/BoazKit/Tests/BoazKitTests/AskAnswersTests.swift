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
        #expect(!AskClearMatch.isIdentification("what does the hotel tab say about check-in?"))
    }

    @Test func descriptionsOfATab() {
        for described in ["the tab with the flight to Paris", "the tab that I used to search flight to Milan",
                          "my page about lentils", "that tab about the hotel", "tab with the flight to Paris",
                          "tab where I booked the hotel", "page about red lentils"] {
            #expect(AskClearMatch.isDescription(described), "\(described)")
        }
        // Questions about what a page holds, plain words and requests to open go to the model.
        for other in ["what does the tab say about X", "the tab says check-in is at 3", "the page mentioned parking",
                      "what time is check-in at my hotel?", "open the recipe tab", "which tab is a recipe",
                      "the flight to Paris", "the tab", "tabs"] {
            #expect(!AskClearMatch.isDescription(other), "\(other)")
        }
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
        // A closed tab only history or memory still holds is the tab asked about when no open tab matches.
        let closed = [AskClearMatch.Candidate(title: "Paris Hotel Deals on Skyscanner", place: .visited),
                      AskClearMatch.Candidate(title: "Cheap flights from Dallas to Paris on Skyscanner", place: .visited)]
            + open
        #expect(AskClearMatch.winner(for: "the tab with the flight to Paris", among: closed, allWords: true) == 1)
        #expect(AskClearMatch.winner(for: "which tab is a recipe", among: closed) == 3)
    }

    @Test func rowsPutTheMatchFirstAndDropTheRest() {
        // The live rows page memory found for "the tab with the flight to Paris" (dev build acb7422).
        let rows = [
            AskClearMatch.Candidate(title: "JavaScript | MDN", place: .space("Work"),
                                    address: "https://developer.mozilla.org/en-US/docs/Web/JavaScript"),
            AskClearMatch.Candidate(title: "Boaz Browser | A Calmer Browser for iPhone & Mac", place: .currentSpace,
                                    address: "https://www.chenkahana.com/boaz"),
            AskClearMatch.Candidate(title: "Cheap flights from Dallas to Paris at Skyscanner", place: .visited,
                                    address: "https://www.skyscanner.net/transport/flights/dfw/cdg/261215/"),
            AskClearMatch.Candidate(title: "Chen Kahana | Independent Apps: Boaz, Jimmy and Edison", place: .visited,
                                    address: "https://www.chenkahana.com/"),
        ]
        #expect(AskClearMatch.rows(for: "the tab with the flight to Paris", among: rows) == [2])
        #expect(AskClearMatch.rows(for: "the tab with the flight to Paris", among: []) == [])
        #expect(AskClearMatch.rows(for: "the tab", among: rows) == [])
    }

    @Test func rowsRankTabsAndPagesByOneScore() {
        let rows = [
            AskClearMatch.Candidate(title: "Milan - Wikipedia", place: .currentSpace,
                                    address: "https://en.wikipedia.org/wiki/Milan"),
            AskClearMatch.Candidate(title: "Hotel Navigli Milano — your booking", place: .currentSpace,
                                    address: "https://example.com/booking"),
            AskClearMatch.Candidate(title: "flights to Milan - Google Search", place: .visited,
                                    address: "https://www.google.com/search?q=flights+to+milan"),
            AskClearMatch.Candidate(title: "Search results", place: .visited,
                                    address: "https://www.kayak.com/flights/TLV-MIL"),
        ]
        // The visited page holding every word outranks the open tab holding one, and the tab holding none goes.
        // Equal scores keep the order given.
        #expect(AskClearMatch.rows(for: "the tab I used to search flights to Milan", among: rows) == [2, 0, 3])
        #expect(AskClearMatch.rows(for: "milan", among: rows) == [0, 2])
    }

    @Test func rowsPutTheClearMatchOnTop() {
        // A question about a tab prefers the open tab that wins (`winner`) over a visited page that scores more.
        let rows = [
            AskClearMatch.Candidate(title: "Paris flights", place: .visited,
                                    address: "https://www.skyscanner.net/flights/paris"),
            AskClearMatch.Candidate(title: "Paris trip", place: .currentSpace, address: "https://example.com/trip"),
        ]
        #expect(AskClearMatch.winner(for: "which tab is about paris flights", among: rows) == 1)
        #expect(AskClearMatch.rows(for: "which tab is about paris flights", among: rows) == [1, 0])
    }

    @Test func questionsAboutTheActivePage() {
        let nyt = "The New York Times - Breaking News, US News, World News and Videos"
        #expect(!AskClearMatch.isAbout("what time is check-in at my hotel?", title: nyt))
        #expect(!AskClearMatch.isAbout("what are its ingredients?", title: nyt))
        #expect(AskClearMatch.isAbout("summarize", title: nyt))
        #expect(AskClearMatch.isAbout("what does this page say about Nvidia?", title: nyt))
        #expect(AskClearMatch.isAbout("what's the price here?", title: "Cheap flights from Dallas to Paris"))
        #expect(AskClearMatch.isAbout("what time is check-in at my hotel?",
                                      title: "Room Mate Collection Giulia, Luxury Hotel in Milan — check-in times"))
        #expect(AskClearMatch.isAbout("what's the top news?", title: nyt))
    }

    @Test func requestsAboutTheCurrentPage() {
        #expect(AskClearMatch.isAboutCurrentPage("summarize this page"))
        #expect(AskClearMatch.isAboutCurrentPage("Summarize"))
        #expect(AskClearMatch.isAboutCurrentPage("please explain this"))
        #expect(AskClearMatch.isAboutCurrentPage("translate the current page"))
        #expect(AskClearMatch.isAboutCurrentPage("what's the price here?"))
        #expect(AskClearMatch.isAboutCurrentPage("what does this tab say about parking?"))
        #expect(!AskClearMatch.isAboutCurrentPage("summarize the tab with the flight to Paris"))
        #expect(!AskClearMatch.isAboutCurrentPage("open the recipe"))
        #expect(!AskClearMatch.isAboutCurrentPage("the tab with the flight to Paris"))
        #expect(!AskClearMatch.isAboutCurrentPage("which tab is a recipe?"))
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
        // List items show as bullets, not raw asterisks; bold inside one still renders.
        let list = AskAnswerText.rendered("You need:\n* 1 cup lentils\n- 2 carrots\n  + **4 cups** broth")
        #expect(String(list.characters) == "You need:\n• 1 cup lentils\n• 2 carrots\n  • 4 cups broth")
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

    @Test func echoedPromptIsStripped() {
        let prompt = AskAnswerText.prompt(context: [
            "Today is Monday, November 30, 2026. The current space is “Personal”.\nPage memory is on.",
            "Open tabs:\n<content>\nIn this space (Personal), 1 open:\nT1\tתל אביב-יפו\the.wikipedia.org\tPersonal\tjust now\nIn Work, 1 open:\nT2\tStandup\tdocs.example\tWork\t\n</content>",
            "The person is looking at T1.",
            "Visited pages that may match:\nNo matching pages.",
        ], question: "what is this page about?")
        #expect(prompt.hasPrefix("Context for this question."))
        #expect(prompt.hasSuffix("\n\nQuestion: what is this page about?"))
        let answer = "This page is about **Tel Aviv-Yafo**, a city."
        #expect(AskAnswerText.withoutEcho("\(prompt)\n\n\(answer)") == answer)
        // The context alone, or without its fence, as runtime-4 showed it.
        let unfenced = prompt.components(separatedBy: "\n").filter { !$0.hasPrefix("Context") && !$0.contains("context>") }
            .joined(separator: "\n").replacingOccurrences(of: "Question:", with: "The person asks:")
        #expect(AskAnswerText.withoutEcho("\(unfenced)\n\n\(answer)") == answer)
        #expect(AskAnswerText.withoutEcho(prompt) == "")
        #expect(AskAnswerText.withoutEcho(unfenced) == "")
    }

    @Test func answersThatOnlyLookLikeThePromptStay() {
        #expect(AskAnswerText.withoutEcho("Today is Monday, November 30.") == "Today is Monday, November 30.")
        #expect(AskAnswerText.withoutEcho("Page memory is off, so I checked open tabs.\nNone is a recipe.")
            == "Page memory is off, so I checked open tabs.\nNone is a recipe.")
        #expect(AskAnswerText.withoutEcho("  Check-in is from 15:00. ") == "Check-in is from 15:00.")
        // A repeated line after the answer isn't the leading echo.
        #expect(AskAnswerText.withoutEcho("It's a recipe.\nOpen tabs:") == "It's a recipe.\nOpen tabs:")
    }

    @Test func modelQuotedRightToLeftTitlesAreIsolated() {
        let none = { (_: String) -> String? in nil }
        #expect(AskAnswerText.naming("I have opened the tab for \"תל אביב-יפו – ויקיפדיה\".", title: none)
            == "I have opened the tab for “\(i("תל אביב-יפו – ויקיפדיה"))”.")
        #expect(AskAnswerText.naming("Opened “שלום”.", title: none) == "Opened “\(i("שלום"))”.")
        // English quotes and already isolated titles stay as they are.
        #expect(AskAnswerText.naming("It says \"hello\".", title: none) == "It says \"hello\".")
        let titled = AskAnswerText.naming("See T1.", title: { _ in "שלום" })
        #expect(titled == "See “\(i("שלום"))”.")
        #expect(AskAnswerText.naming(titled, title: none) == titled)
    }

    @Test func tabListingQuestions() {
        for question in ["what tabs do I have open", "What tabs do I have open?", "list my tabs", "which tabs are open?",
                         "show me all my open tabs", "how many tabs do I have open", "what are my open tabs",
                         "What's open in my tabs?", "can you list my tabs please", "which tabs are open in this space"] {
            #expect(AskTabListing.isListing(question), "\(question)")
        }
        for question in ["which tab is a recipe", "what tabs are about cooking", "list tabs about Milan",
                         "which tabs are open in Work", "open my tabs", "close all my tabs", "tabs", "what tab is open",
                         "what is this page about?", "which tabs have my hotel booking"] {
            #expect(!AskTabListing.isListing(question), "\(question)")
        }
    }

    @Test func tabListingIsGroupedByThisSpaceFirst() {
        let answer = AskTabListing.answer([
            .init(name: "Work", isCurrent: false, titles: ["Standup", "Docs"]),
            .init(name: "Personal", isCurrent: true, titles: ["Hotel", "Recipe", "תל אביב-יפו"]),
            .init(name: "Empty", isCurrent: false, titles: []),
        ])
        #expect(answer == "In this space (\(i("Personal"))), 3 open: “\(i("Hotel"))”, “\(i("Recipe"))”, “\(i("תל אביב-יפו"))”. "
            + "In \(i("Work")), 2 open: “\(i("Standup"))”, “\(i("Docs"))”.")
        #expect(!answer.contains("user"))
        let many = AskTabListing.answer([.init(name: "P", isCurrent: true, titles: (1...10).map { "Tab \($0)" })])
        #expect(many.hasPrefix("In this space (\(i("P"))), 10 open: “\(i("Tab 1"))”"))
        #expect(many.hasSuffix("“\(i("Tab 8"))”, and 2 more."))
        #expect(AskTabListing.answer([.init(name: "P", isCurrent: true, titles: []),
                                      .init(name: "W", isCurrent: false, titles: ["A"])])
            == "No tabs are open in this space (\(i("P"))). In \(i("W")), 1 open: “\(i("A"))”.")
        #expect(AskTabListing.answer([]) == "You have no tabs open.")
    }

    @Test func historyListingQuestions() {
        #expect(AskHistoryListing.match("which tabs did I close") == .any)
        #expect(AskHistoryListing.match("what tabs did I close today") == .today)
        #expect(AskHistoryListing.match("recently closed tabs") == .any)
        #expect(AskHistoryListing.match("show my closed tabs") == .any)
        #expect(AskHistoryListing.match("what did I look at yesterday") == .yesterday)
        #expect(AskHistoryListing.match("what did I browse today") == .today)
        #expect(AskHistoryListing.match("my history") == .any)
        // Goes elsewhere: the open-tab listing, a topic word (the history/candidates path already covers it), or a
        // clear-match identification question.
        #expect(AskHistoryListing.match("what tabs do I have open") == nil)
        #expect(AskHistoryListing.match("the tab I closed about recipes") == nil)
        #expect(AskHistoryListing.match("which tab is a recipe") == nil)
    }

    @Test func historyListingAnswerText() {
        #expect(AskHistoryListing.answer([], period: .any) == "Nothing in your history.")
        #expect(AskHistoryListing.answer([], period: .yesterday) == "Nothing in your history for yesterday.")
        #expect(AskHistoryListing.answer(["A", "B"], period: .today)
            == "Today you visited 2 pages you don't have open now: “\(i("A"))”, “\(i("B"))”. Pick one to open it again.")
        #expect(AskHistoryListing.answer(["A", "B"], period: .any)
            == "You visited 2 pages you don't have open now: “\(i("A"))”, “\(i("B"))”. Pick one to open it again.")
        let many = AskHistoryListing.answer((1...10).map { "Tab \($0)" }, period: .any)
        #expect(many.hasPrefix("You visited 10 pages you don't have open now: “\(i("Tab 1"))”"))
        #expect(AskHistoryListing.answer(["A"], period: .yesterday)
            == "Yesterday you visited 1 page you don't have open now: “\(i("A"))”. Pick one to open it again.")
        #expect(many.hasSuffix("“\(i("Tab 8"))”, and 2 more. Pick one to open it again."))
    }

    @Test func historyListingDateRanges() {
        let now = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        #expect(AskHistoryListing.range(for: .any, now: now, calendar: calendar) == (nil, nil))
        let today = AskHistoryListing.range(for: .today, now: now, calendar: calendar)
        #expect(today.since == calendar.startOfDay(for: now))
        #expect(today.until == nil)
        let yesterday = AskHistoryListing.range(for: .yesterday, now: now, calendar: calendar)
        #expect(yesterday.since == calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)))
        #expect(yesterday.until == calendar.startOfDay(for: now))
    }
}
