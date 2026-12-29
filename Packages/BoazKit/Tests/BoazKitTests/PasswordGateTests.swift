import Foundation
import Testing
@testable import BoazKit

@MainActor
@Suite("PasswordGate")
struct PasswordGateTests {
    @MainActor private final class Owner: DeviceOwnerAuthenticating {
        var answer = true
        var asked: [String] = []
        var meanwhile: () async -> Void = {}

        func authenticate(_ reason: String) async -> Bool {
            asked.append(reason)
            await meanwhile()
            return answer
        }
    }

    @MainActor private final class Clock { var now = Date(timeIntervalSince1970: 0) }

    private let owner = Owner()
    private let clock = Clock()
    private let gate: PasswordGate
    private let example = SavedPassword(host: "example.com", username: "zoe")
    private let other = SavedPassword(host: "other.org", username: "zoe")

    init() {
        let clock = clock
        gate = PasswordGate(owner: owner, now: { clock.now })
    }

    @Test("Opening the page doesn't pay for a password")
    func openThenReveal() async {
        #expect(await gate.open())
        #expect(await gate.reveal(example))
        #expect(owner.asked == ["show your saved passwords", "show your password for example.com"])
    }

    @Test("A password shown again within a minute doesn't ask, and does after it")
    func lease() async {
        #expect(await gate.reveal(example))
        clock.now += 59
        #expect(await gate.reveal(example))
        #expect(owner.asked.count == 1)
        clock.now += 1
        #expect(await gate.reveal(example))
        #expect(owner.asked.count == 2)
    }

    @Test("The minute is for one sign-in, and another ends it")
    func leaseIsForOneRow() async {
        #expect(await gate.reveal(example))
        #expect(await gate.reveal(other))
        #expect(await gate.reveal(example))
        #expect(owner.asked.count == 3)
    }

    @Test("Refused, nothing is shown and the next try asks")
    func refused() async {
        owner.answer = false
        #expect(await !gate.reveal(example))
        owner.answer = true
        #expect(await gate.reveal(example))
        #expect(owner.asked.count == 2)
    }

    @Test("Locking ends the minute")
    func lockEndsLease() async {
        #expect(await gate.reveal(example))
        gate.lock()
        #expect(await gate.reveal(example))
        #expect(owner.asked.count == 2)
    }

    @Test("Locked while the prompt is up, its answer opens nothing")
    func lockedMeanwhile() async {
        owner.meanwhile = { [gate] in gate.lock() }
        #expect(await !gate.open())
        #expect(await !gate.reveal(example))
        owner.meanwhile = {}
        #expect(await gate.reveal(example))
        #expect(owner.asked.count == 3)
    }

    @Test("The page has two minutes from its last use")
    func idle() async {
        #expect(await gate.open())
        clock.now += 119
        #expect(gate.timeLeft == 1)
        gate.touch()
        clock.now += 119
        #expect(gate.timeLeft == 1)
        clock.now += 1
        #expect(gate.timeLeft == 0)
        gate.touch()
        #expect(gate.timeLeft == 0)
    }

    @Test("One prompt at a time")
    func oneAtATime() async {
        owner.meanwhile = { [gate, other] in
            #expect(gate.isAsking)
            #expect(await !gate.reveal(other))
        }
        #expect(await gate.open())
        #expect(owner.asked.count == 1)
        #expect(!gate.isAsking)
    }
}
