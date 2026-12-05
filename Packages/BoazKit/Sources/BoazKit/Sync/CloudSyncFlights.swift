/// Serializes explicit CloudKit passes across actor suspensions. Requests arriving during a pass share
/// one follow-up, so a change announced after the current cursor read still gets a fresh fetch.
@MainActor
final class CloudSyncFlights {
    typealias Pass = @MainActor () async -> Void

    private var active: Task<Void, Never>?
    private var pending: (task: Task<Void, Never>, pass: Pass)?

    func request(_ pass: @escaping Pass) -> Task<Void, Never> {
        if let task = pending?.task {
            // Use the most recent request's engine if it was replaced while the old pass finished.
            pending?.pass = pass
            return task
        }
        if let active {
            let task = Task {
                await active.value
                guard let pending else { return }
                self.active = pending.task
                self.pending = nil
                await pending.pass()
                self.active = nil
            }
            pending = (task, pass)
            return task
        }
        let task = Task {
            await pass()
            active = nil
        }
        active = task
        return task
    }
}
