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

    @Test func hebrewTextIsUntouched() {
        let title = "\u{2068}מלון רום מייט ג׳וליה – הזמנה\u{2069}"
        #expect(AskGrounding.isGrounded("“\(title)” פתוח במרחב הזה.", in: hotel))
        #expect(AskGrounding.isGrounded("הצ׳ק-אין ב-15:00.", in: hotel))
        #expect(!AskGrounding.isGrounded("הצ׳ק-אין ב-08:10.", in: hotel))
        #expect(AskGrounding.facts(in: title).isEmpty)
    }
}
