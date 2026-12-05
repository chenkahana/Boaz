import Testing
@testable import BoazKit

@MainActor
@Suite("CloudSyncFlights")
struct CloudSyncFlightsTests {
    @Test("Pushes during a poll share a follow-up and read the saved cursor in order")
    func pushOverlapsPoll() async throws {
        let flights = CloudSyncFlights()
        let (pollStarted, didStartPoll) = AsyncStream<Void>.makeStream()
        let (pollCanWrite, releasePoll) = AsyncStream<Never>.makeStream()
        let store = try BoazStore.inMemory()
        let key = BoazStore.directFetchTokenKey
        try store.setSyncSetting("0", for: key)
        var reads: [Int] = []
        var writes: [Int] = []

        let poll = flights.request {
            let read = store.syncSetting(key).flatMap(Int.init) ?? -1
            reads.append(read)
            didStartPoll.yield(())
            didStartPoll.finish()
            for await _ in pollCanWrite {}
            try? store.setSyncSetting(String(read + 1), for: key)
            writes.append(read + 1)
        }
        for await _ in pollStarted {}
        let push: CloudSyncFlights.Pass = {
            let read = store.syncSetting(key).flatMap(Int.init) ?? -1
            reads.append(read)
            try? store.setSyncSetting(String(read + 1), for: key)
            writes.append(read + 1)
        }
        let firstPush = flights.request(push)
        let secondPush = flights.request(push)
        releasePoll.finish()
        await poll.value
        await firstPush.value
        await secondPush.value

        #expect(reads == [0, 1])
        #expect(writes == [1, 2])
        #expect(store.syncSetting(key) == "2")
    }

    @Test("A replacement engine can take over a pending pass, without overlapping the old flight")
    func replacementEngine() async {
        let flights = CloudSyncFlights()
        let (oldCanFinish, releaseOld) = AsyncStream<Never>.makeStream()
        var events: [String] = []
        let old = flights.request {
            events.append("old started")
            for await _ in oldCanFinish {}
            events.append("old finished")
        }
        let obsolete = flights.request { events.append("obsolete follow-up") }
        let replacement = flights.request { events.append("replacement") }

        releaseOld.finish()
        await old.value
        await obsolete.value
        await replacement.value
        await flights.request { events.append("next") }.value
        #expect(events == ["old started", "old finished", "replacement", "next"])
    }

    @Test("A push arriving during the follow-up lands in a new pass")
    func latePushDuringFollowUp() async {
        let flights = CloudSyncFlights()
        let (pollCanFinish, releasePoll) = AsyncStream<Never>.makeStream()
        let (pushStarted, didStartPush) = AsyncStream<Void>.makeStream()
        let (pushCanFinish, releasePush) = AsyncStream<Never>.makeStream()
        var events: [String] = []
        let poll = flights.request {
            for await _ in pollCanFinish {}
            events.append("poll")
        }
        let push = flights.request {
            events.append("early push started")
            didStartPush.yield(())
            didStartPush.finish()
            for await _ in pushCanFinish {}
            events.append("early push finished")
        }
        releasePoll.finish()
        for await _ in pushStarted {}
        let latePush = flights.request { events.append("late push") }
        releasePush.finish()
        await poll.value
        await push.value
        await latePush.value

        #expect(events == ["poll", "early push started", "early push finished", "late push"])
    }
}
