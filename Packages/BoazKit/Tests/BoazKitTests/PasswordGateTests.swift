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
        gate = PasswordGate(owner: owner, read: { "secret of \($0.site)" }, now: { clock.now })
    }

    @Test("Opening the page doesn't pay for a password")
    func openThenReveal() async throws {
        #expect(await gate.open())
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(owner.asked == ["show your saved passwords", "show your password for example.com"])
    }

    @Test("A password shown again within a minute doesn't ask, and does after it")
    func lease() async throws {
        #expect(try await gate.reveal(example) == "secret of example.com")
        clock.now += 59
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(owner.asked.count == 1)
        clock.now += 1
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(owner.asked.count == 2)
    }

    @Test("The minute is for one sign-in, and another ends it")
    func leaseIsForOneRow() async throws {
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(try await gate.reveal(other) == "secret of other.org")
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(owner.asked.count == 3)
    }

    @Test("Refused, nothing is shown and the next try asks")
    func refused() async throws {
        owner.answer = false
        #expect(try await gate.reveal(example) == nil)
        owner.answer = true
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(owner.asked.count == 2)
    }

    @Test("Locking ends the minute")
    func lockEndsLease() async throws {
        #expect(try await gate.reveal(example) == "secret of example.com")
        gate.lock()
        #expect(try await gate.reveal(example) == "secret of example.com")
        #expect(owner.asked.count == 2)
    }

    @Test("Locked while the prompt is up, its answer opens nothing")
    func lockedMeanwhile() async throws {
        owner.meanwhile = { [gate] in gate.lock() }
        #expect(await !gate.open())
        #expect(try await gate.reveal(example) == nil)
        owner.meanwhile = {}
        #expect(try await gate.reveal(example) == "secret of example.com")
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
            let second = try? await gate.reveal(other)
            #expect(second == nil)
        }
        #expect(await gate.open())
        #expect(owner.asked.count == 1)
        #expect(!gate.isAsking)
    }

    @Test("Filling asks each time, and reads nothing when refused")
    func fill() async throws {
        var reads = 0
        let access = PasswordAccess(owner: owner, read: { _ in reads += 1; return "secret" })
        #expect(try await access.fill(example) == "secret")
        #expect(try await access.fill(example) == "secret")
        owner.answer = false
        #expect(try await access.fill(example) == nil)
        #expect(reads == 2)
        #expect(owner.asked == Array(repeating: "fill your password for example.com", count: 3))
    }

    @Test("The AutoFill list asks once for the list and the pick")
    func unlock() async throws {
        let access = PasswordAccess(owner: owner, read: { _ in "secret" })
        let unlocked = await access.unlock()
        #expect(try unlocked?.password(for: example) == "secret")
        #expect(owner.asked.count == 1)
        owner.answer = false
        let refused = await access.unlock()
        #expect(refused.map { _ in true } == nil)
    }
}
