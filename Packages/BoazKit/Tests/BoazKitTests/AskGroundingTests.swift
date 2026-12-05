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
}
