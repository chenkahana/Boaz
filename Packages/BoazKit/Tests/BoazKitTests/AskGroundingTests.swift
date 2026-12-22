import Foundation
import Testing
@testable import BoazKit

@Suite("AskGrounding")
struct AskGroundingTests {
    private let hotel = [
        "Today is Monday, November 30, 2026. The current space is “Trips”.",
        "T1\tRoom Mate Giulia\troom-matehotels.com\tTrips\t2h ago\tWhat are the check-in and check-out times? - "
            + "Check-in: From 3:00 p.m., with the possibility of an earlier check-in. - Check-out: By 12:00 noon.",
    ]

    @Test func activePageGroundingRequiresTextFromThisAttempt() {
        #expect(!AskGrounding.supportsPageAnswer("It is about a rebellion.", evidence: ""))
        #expect(!AskGrounding.supportsPageAnswer("", evidence: "Article body"))
        let wikipedia = "The organization was founded in 1852."
        #expect(AskGrounding.supportsPageAnswer("It was founded in 1852 (P1).", evidence: wikipedia))
        #expect(!AskGrounding.supportsPageAnswer("It was founded in 1870 (T2).", evidence: wikipedia))
    }

    @Test func aRecipeCannotBorrowAnotherPagesDuration() {
        let recipe = "Preparation time: 20 minutes. Total time: 50 minutes."
        let other = "Baking time for another recipe: 1 hour 15 minutes."
        #expect(AskGrounding.isGrounded("It takes 1 h 15 min.", in: [recipe, other]))
        #expect(!AskGrounding.supportsPageAnswer("It takes 1 h 15 min.", evidence: recipe))
        #expect(AskGrounding.supportsPageAnswer("It takes 50 minutes.", evidence: recipe))
    }

    @Test func aTimeThePageDoesNotHoldIsRejected() {
        #expect(!AskGrounding.isGrounded("Check-in time at your hotel is 08:10.", in: hotel))
        #expect(!AskGrounding.isGrounded("Check-in is from 2 pm.", in: hotel))
    }

    @Test func theSameTimeWrittenAnotherWayIsKept() {
        for answer in ["Check-in is from 15:00.", "Check-in is from 3 pm.", "Check-in starts at 3:00 p.m.",
                       "Check-in is at 3pm and check-out at noon.", "Check-out is by 12 p.m."] {
            #expect(AskGrounding.isGrounded(answer, in: hotel), "\(answer)")
        }
    }

    @Test func pricesMustBeInTheSources() {
        let flights = ["P1\tpage\tFlights to Milan\tgoogle.com\t1d ago\tNonstop from $242, 9h 15m"]
        #expect(!AskGrounding.isGrounded("The cheapest flight to Milan is $218.", in: flights))
        #expect(AskGrounding.isGrounded("Flights to Milan start at $242.", in: flights))
        #expect(AskGrounding.isGrounded("Flights to Milan start at 242 USD.", in: flights))
        #expect(AskGrounding.isGrounded("The cheapest is £1,299.", in: ["Total £1299"]))
        #expect(!AskGrounding.isGrounded("It costs €642.", in: flights))
    }

    @Test func durationsAndDates() {
        let flights = ["P1\tpage\tFlights to Milan\tgoogle.com\t1d ago\tNonstop from $242, 9h 15m, Dec 12"]
        #expect(AskGrounding.isGrounded("The flight takes 9 hours 15 minutes.", in: flights))
        #expect(AskGrounding.isGrounded("The flight is 9h 15.", in: flights))
        #expect(!AskGrounding.isGrounded("The flight takes 2 hours.", in: flights))
        #expect(AskGrounding.isGrounded("You looked at it 1 day ago.", in: flights))
        #expect(AskGrounding.isGrounded("It leaves on 12 December.", in: flights))
        #expect(!AskGrounding.isGrounded("It leaves on December 14.", in: flights))
        #expect(AskGrounding.isGrounded("Today is November 30.", in: hotel))
    }

    @Test func anAnswerWithoutFactsIsKept() {
        #expect(AskGrounding.isGrounded("“Room Mate Giulia” is the hotel page in this space.", in: hotel))
        #expect(AskGrounding.isGrounded("You have it open in Trips.", in: []))
        // Ledger ids are not numbers.
        #expect(AskGrounding.isGrounded("T2 is your hotel booking.", in: hotel))
    }

    @Test func aQuestionAboutItIsGroundedInItsOwnRowsOnly() {
        // The Skyscanner tab was closed: its summary is a page row. "It" is the Kautokeino tab, also listed as a page.
        let turn = ["""
            Today is Tuesday, December 1, 2026.
            Open tabs:
            <content>
            T1\tKautokeino rebellion - Wikipedia\ten.wikipedia.org\tPersonal\t5m ago\tThe Sámi uprising of 1852.
            </content>
            In the question, “it” is T1.
            Visited pages that may match:
            <content>
            P1\tpage\tCheap flights from Tel Aviv to Paris\tskyscanner.net\t4m ago\tCheapest £72, leaves 14:35
            P2\tpage\tKautokeino rebellion - Wikipedia\ten.wikipedia.org\t5m ago\tThe museum opens at 10:00.
            </content>
            """]
        let borrowed = "The cheapest flight from Tel Aviv to Paris costs £72."
        #expect(AskGrounding.isGrounded(borrowed, in: turn))
        #expect(!AskGrounding.isGrounded(borrowed, in: AskGrounding.sources(turn, about: ["T1", "P2"])))
        #expect(AskGrounding.isGrounded("It opens at 10:00.", in: AskGrounding.sources(turn, about: ["T1", "P2"])))
        #expect(AskGrounding.isGrounded("Today is December 1.", in: AskGrounding.sources(turn, about: ["T1"])))
        // "Them" is every tab and page the last turn named; "it" is the first.
        let named = [AskCarryOver.Turn(question: "which tabs are open?", answer: "Two.",
                                       named: [.init(id: "T1", title: "Kautokeino"), .init(id: "P1", title: "Flights")])]
        #expect(AskCarryOver.referents(of: "which of them is cheapest?", in: named).map(\.id) == ["T1", "P1"])
        #expect(AskCarryOver.referents(of: "how much is it?", in: named).map(\.id) == ["T1"])
        // A question naming its own subject keeps "it" for that subject, and in the panel it opens nothing.
        let kautokeino = AskCarryOver.Named(id: "T1", title: "Kautokeino rebellion - Wikipedia")
        let titles = [kautokeino.title, "Cheap flights from Tel Aviv to Paris at Skyscanner"]
        let flight = "how much was the cheapest flight to Paris I looked at, and when does it leave?"
        #expect(!AskCarryOver.stillRefersTo(kautokeino, in: flight, among: titles + [titles[1]]))
        // Two titles holding as many of its words: no clear subject, "it" stays.
        #expect(AskCarryOver.stillRefersTo(kautokeino, in: flight, among: titles + ["Paris flight deals"]))
        #expect(AskClearMatch.isQuestion(flight))
        for question in ["what time does it open tomorrow and how much is a ticket?", "how long does the flight take?",
                         "is my flight tab still open?"] {
            #expect(AskClearMatch.isQuestion(question), "\(question)")
        }
        for request in ["open it", "can you open the flight tab?", "please show me the recipe", "take me there"] {
            #expect(!AskClearMatch.isQuestion(request), "\(request)")
        }
        #expect(AskClearMatch.isDescription("the tab with the flight to Paris?"))
        #expect(AskCarryOver.stillRefersTo(kautokeino, in: "what time does it open tomorrow and how much is a ticket?",
                                           among: titles))
        let skyscanner = AskCarryOver.Named(id: "T2", title: titles[1])
        #expect(AskCarryOver.stillRefersTo(skyscanner, in: "which airline flies it?", among: titles))
    }

    @Test func hebrewTextIsUntouched() {
        let title = "\u{2068}מלון רום מייט ג׳וליה – הזמנה\u{2069}"
        #expect(AskGrounding.isGrounded("“\(title)” פתוח במרחב הזה.", in: hotel))
        #expect(AskGrounding.isGrounded("הצ׳ק-אין ב-15:00.", in: hotel))
        #expect(!AskGrounding.isGrounded("הצ׳ק-אין ב-08:10.", in: hotel))
        #expect(AskGrounding.facts(in: title).isEmpty)
    }

    /// What one Mac turn listed: three open tabs with their snippets, and a page read earlier.
    private let kitchen = ["""
        Today is Tuesday, December 22, 2026. The current space is “Personal”.
        Open tabs:
        <content>
        In this space (Personal), 3 open:
        T1\tRustic Sourdough Bread Recipe | King Arthur Baking\twww.kingarthurbaking.com\tthis Mac · Personal\t5m ago\tAllow the dough to rise until it's doubled in size, about 1 1/2 hours.
        T2\tBeginner's Sourdough Bread (With Video) | The Perfect Loaf\twww.theperfectloaf.com\tthis Mac · Personal\t5m ago\tYou need a healthy sourdough starter that shows consistent signs of fermentation each day.
        T3\tSourdough - Wikipedia\ten.wikipedia.org\tthis Mac · Personal\t1h ago\tOne of the oldest sourdough breads dates from 3700 BC.
        </content>
        Visited pages that may match:
        <content>
        P1\tpage\tParis - Travel guide\tguide.example\tthis Mac · Work\t2d ago\tThe museum opens at 10:00.
        P2\thistory\tWeb Vitals | web.dev\tweb.dev\tthis Mac · Work\t6d ago
        </content>
        """]

    @Test func anAnswerCitesThePageItNames() {
        // The model is told to name pages by title, never by id.
        for (answer, ids) in [
            ("The history is on the \"Sourdough - Wikipedia\" page.", ["T3"]),
            ("You were reading the sourdough recipe from The Perfect Loaf.", ["T2"]),
            ("The rustic sourdough bread recipe is the one you had open.", ["T1"]),
            ("“Web Vitals” is in your history.", ["P2"]),
            ("Try Wikipedia, or the recipe on King Arthur Baking.", ["T1", "T3"]),
        ] {
            #expect(AskGrounding.cited(by: answer, in: kitchen) == ids, "\(answer)")
        }
    }

    @Test func anAnswerThatNamesNoPageCitesTheOneItsFactsComeFrom() {
        for (answer, ids) in [
            ("Let it rise for about 1.5 hours.", ["T1"]),
            ("The oldest sourdough bread was made in 3700 BC.", ["T3"]),
            ("You need a healthy sourdough starter that shows consistent signs of fermentation.", ["T2"]),
            ("It opens at 10 a.m.", ["P1"]),
        ] {
            #expect(AskGrounding.cited(by: answer, in: kitchen) == ids, "\(answer)")
        }
    }

    @Test func anAnswerCitesNoPageItWasNotBuiltFrom() {
        for answer in [
            // A topic in an answer isn't the page titled with it.
            "The flight to Paris leaves at noon.", "Sourdough needs patience.",
            "I couldn't find that in your tabs and pages.",
            // How long ago a page was listed, and today's date, are no page's facts.
            "Today is December 22, 2026.", "You looked at it 2 days ago.",
        ] {
            #expect(AskGrounding.cited(by: answer, in: kitchen).isEmpty, "\(answer)")
        }
        // Two pages say it: neither is known to be the one.
        let both = ["T1\tSoup A\ta.example\tHome\t\tReady in 50 minutes.\nT2\tSoup B\tb.example\tHome\t\tReady in 50 minutes."]
        #expect(AskGrounding.cited(by: "It takes 50 minutes.", in: both).isEmpty)
        // The same page as a tab and as a remembered state is one page.
        let same = ["T1\tSoup A\ta.example\tHome\t\tReady in 50 minutes.\nP1\tstate\tSoup A\ta.example\tHome\t2h ago\tReady in 50 minutes."]
        #expect(AskGrounding.cited(by: "It takes 50 minutes.", in: same,
                                  samePageIDs: { _ in ["T1", "P1"] }) == ["T1"])
        // It keeps the titles of both rows, so another page with one of them isn't the only one named.
        let titled = ["T1\tCurrent stay\ta.example\tHome\t\tRoom 4\nP1\tstate\tHotel Details\ta.example\tHome\t2h ago\tRoom 4",
                      "T2\tHotel Details\tb.example\tHome\t\tRoom 9"]
        #expect(AskGrounding.cited(by: "See “Hotel Details”.", in: titled,
                                  samePageIDs: { $0 == "T2" ? ["T2"] : ["T1", "P1"] }).isEmpty)
    }

    @Test func theQuestionIsNoSource() {
        let row = "T1\tSoup\ta.example\tHome\t\tReady in 50 minutes."
        let prompt = AskAnswerText.prompt(context: [row], question: "About the soup.\nDoes it take 50 minutes?")
        #expect(AskGrounding.cited(by: "It takes 50 minutes.", in: [prompt]) == ["T1"])
    }

    @Test func sameTitleAndHostDoNotMergeDistinctPages() {
        let first = "T1\tHotel Details\tbooking.example\tTrips\t\tCheck-in from 14:00."
        let second = "P2\tpage\tHotel Details\tbooking.example\tTrips\t\tCheck-in from 18:30."
        for sources in [[first, second], [second, first]] {
            #expect(AskGrounding.cited(by: "Check-in starts at 18:30.", in: sources) == ["P2"])
            #expect(AskGrounding.cited(by: "Check-in starts at 14:00.", in: sources) == ["T1"])
            #expect(AskGrounding.cited(by: "See “Hotel Details”.", in: sources).isEmpty)
        }
    }

    @Test func repeatedRowsWithTheSameIDShareEvidence() {
        let rows = ["P1\tpage\tHotel Details\tbooking.example\tTrips\t\tCheck-in from 14:00.",
                    "P1\tstate\tHotel Details\tbooking.example\tTrips\t\tCheck-in from 14:00."]
        #expect(AskGrounding.cited(by: "Check-in starts at 14:00.", in: rows) == ["P1"])
    }

    @Test func mixedNumbersAreOneDuration() {
        let page = ["Allow the dough to rise until it's doubled in size, about 1 1/2 hours."]
        for answer in ["About 1 1/2 hours.", "About 1½ hours.", "About 1.5 hours.", "About 90 minutes.",
                       "About 1 hour and 30 minutes."] {
            #expect(AskGrounding.isGrounded(answer, in: page), "\(answer)")
        }
        #expect(!AskGrounding.isGrounded("About 2 hours.", in: page))
        #expect(AskGrounding.isGrounded("Rest it for 45 minutes.", in: ["Rest it for ¾ hour."]))
        // A date and an amount without a unit of time stay as they are.
        #expect(AskGrounding.facts(in: "5/3/2026").contains(.date([503, 305])))
        #expect(AskGrounding.facts(in: "1 1/2 cups").isEmpty)
    }
}
