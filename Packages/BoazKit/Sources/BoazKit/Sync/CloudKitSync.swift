import CloudKit
import Foundation
import GRDB
import Observation
import os

/// Mirrors the store to the user's private CloudKit database (zone "Boaz") with `CKSyncEngine`.
///
/// Local writes are queued by database triggers, so every write path syncs without extra calls. Server changes are
/// applied through `BoazStore.applyServerChanges`, which merges with unsent local edits (`SyncMerge`).
/// Without the iCloud entitlement or an iCloud account it stays idle and says why in `status`.
@MainActor @Observable
public final class CloudKitSync {
    public enum Status: Equatable, Sendable {
        case idle
        /// Sync can't run in this build or on this device (missing entitlement, restricted account…).
        case unavailable(String)
        case noAccount
        case syncing
        case error(String)
        case upToDate(Date)
    }

    public static let defaultContainerIdentifier = "iCloud.com.chenkahana.boaz"

    public private(set) var status: Status = .idle
    /// Types whose uploads iCloud refused this session (until the Production schema is deployed, it has no
    /// `SpaceRoute` or `PageSummary` type). Not an error: only those records stay on this device, queued, and they
    /// aren't offered again until the next launch. A type is cleared by its first upload that succeeds.
    public private(set) var refusedTypes: Set<SyncRecordType> = []
    /// The types a missing schema may refuse; any other refusal is an error.
    nonisolated static let refusableTypes: Set<SyncRecordType> = [.spaceRoute, .pageSummary]
    public var refusesSpaceRoutes: Bool { refusedTypes.contains(.spaceRoute) }
    public var refusesPageSummaries: Bool { refusedTypes.contains(.pageSummary) }
    public let containerIdentifier: String
    /// Runs right before the engine starts (at launch or when an iCloud account appears), e.g. to retire another
    /// transport that drains the same pending queue.
    @ObservationIgnored public var willStartEngine: (@MainActor () async -> Void)?

    @ObservationIgnored private let store: BoazStore
    @ObservationIgnored private var sendFailures = SendFailures()
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var container: CKContainer?
    @ObservationIgnored private var queueTask: Task<Void, Never>?
    @ObservationIgnored private var accountObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private let syncFlights = CloudSyncFlights()
    /// The engine started without saved state, so `startEngine` already queued what this account should get.
    @ObservationIgnored private var startedFresh = false

    private static let log = Logger(subsystem: "com.chenkahana.boaz", category: "sync")

    public init(store: BoazStore, containerIdentifier: String = CloudKitSync.defaultContainerIdentifier) {
        self.store = store
        self.containerIdentifier = containerIdentifier
    }

    public var isRunning: Bool { engine != nil }

    /// Starts syncing when the build is entitled and an iCloud account is signed in; otherwise sets `status` and
    /// waits for an account change. Safe to call repeatedly; a call during a start waits for that start.
    public func start() async {
        if let starting { return await starting.value }
        guard engine == nil else { return }
        let task = Task { await checkAccountAndStart() }
        starting = task
        await task.value
        starting = nil
    }

    private func checkAccountAndStart() async {
        if let reason = CloudKitEntitlements.missingReason(containerIdentifier: containerIdentifier) {
            Self.log.notice("Sync unavailable: \(reason, privacy: .public)")
            status = .unavailable(reason)
            return
        }
        let container = self.container ?? CKContainer(identifier: containerIdentifier)
        self.container = container
        observeAccountChanges()

        let account: CKAccountStatus
        do {
            account = try await container.accountStatus()
        } catch {
            Self.log.error("Account status failed: \(error, privacy: .public)")
            status = .error(error.localizedDescription)
            return
        }
        switch account {
        case .available:
            let user: String
            do { user = try await container.userRecordID().recordName } catch { return report(error) }
            await willStartEngine?()
            // Never upload one Apple ID's library into another (Apple's CKSyncEngine sample deletes local data on
            // sign-out and account switch). The same account signing back in just re-fetches; a different one
            // starts this device clean and takes that account's library.
            let previous = store.syncSetting(BoazStore.cloudUserKey)
            // Development and Production are separate databases (a Debug build and the DMG never see each other's
            // records), and the user record name may differ between them, so comparing it across them says nothing
            // about the account. A library that last synced with the other environment keeps its data and uploads
            // all of it here. Libraries from before the environment was recorded count as Development; for one that
            // came from a release build, that costs one extra full upload.
            let environment = CloudKitEntitlements.environment
            let switchedEnvironment = previous != nil
                && (store.syncSetting(BoazStore.cloudEnvironmentKey) ?? "Development") != environment
            do {
                if switchedEnvironment {
                    Self.log.notice("Now syncing with CloudKit \(environment, privacy: .public): uploading everything")
                    try store.resetSyncState(reuploadAll: true)
                } else if let previous, previous != user {
                    try startClean()
                }
                try store.setSyncSetting(user, for: BoazStore.cloudUserKey)
                try store.setSyncSetting(environment, for: BoazStore.cloudEnvironmentKey)
            } catch { return report(error) }
            guard store.syncSetting(BoazStore.cloudPurgedKey) == nil else {
                status = .error(Self.purgedMessage)
                return
            }
            startEngine(database: container.privateCloudDatabase, uploadAll: previous == nil || switchedEnvironment)
        case .noAccount:
            status = .noAccount
        case .restricted:
            status = .unavailable("iCloud is restricted on this device.")
        case .temporarilyUnavailable:
            status = .unavailable("iCloud is temporarily unavailable. Try again in a moment.")
        case .couldNotDetermine:
            status = .error("Couldn't determine the iCloud account status.")
        @unknown default:
            status = .error("Unknown iCloud account status.")
        }
        Self.log.notice("Sync status: \(String(describing: self.status), privacy: .public)")
    }

    /// Fetches then sends right away instead of waiting for the engine's schedule.
    public func syncNow() async {
        guard !Task.isCancelled else { return }
        if engine == nil { await start() }
        guard let engine, !Task.isCancelled else { return }
        await syncFlights.request { [weak self] in
            await self?.syncPass(using: engine)
        }.value
    }

    private func syncPass(using engine: CKSyncEngine) async {
        guard engine === self.engine else { return }
        // Picks up changes queued by the share extension or widgets: this process's observation can't see them.
        if let queue = try? store.pendingSyncChanges() { hand(queue) }
        status = .syncing
        sendFailures = SendFailures()
        do {
            try await engine.fetchChanges()
            guard engine === self.engine else { return }
            try await fetchZoneDirectly(engine)
            guard engine === self.engine else { return }
            try await engine.sendChanges()
            // An error or a sign-out reported meanwhile stands.
            if engine === self.engine, case .syncing = status { status = .upToDate(.now) }
        } catch {
            if sendFailures.explain(error) {
                // Not an error: those records stay queued (`refusedTypes`) and everything else was sent.
                if engine === self.engine, case .syncing = status { status = .upToDate(.now) }
                return
            }
            Self.log.error("Sync failed: \(error, privacy: .public)")
            if engine === self.engine { status = .error(error.localizedDescription) }
        }
    }

    /// What `handleSent` saw since the current pass started, to tell a refusal from any other failed send.
    struct SendFailures {
        /// The exact saves iCloud refused because its schema lacks their type.
        var refusedSaves: Set<CKRecord.ID> = []
        /// A delete failed, so something the user removed is still in iCloud.
        var hasFailedDeletes = false

        /// Whether a thrown send error is about nothing but `refusedSaves`; an error that names no items never is.
        func explain(_ error: any Error) -> Bool {
            guard !hasFailedDeletes, let error = error as? CKError, error.code == .partialFailure,
                  let items = error.partialErrorsByItemID, !items.isEmpty else { return false }
            return items.keys.allSatisfy { ($0 as? CKRecord.ID).map(refusedSaves.contains) ?? false }
        }
    }

    /// Whether iCloud refused a save because its schema has no such record type. CloudKit has no error code of its own
    /// for this, only the server's message (recorded in #208), so anything else counts as an unexpected error.
    nonisolated static func isMissingSchema(_ error: CKError, for type: SyncRecordType) -> Bool {
        refusableTypes.contains(type)
            && "\(error)".localizedCaseInsensitiveContains("Cannot create new type \(type.rawValue) in production schema")
    }

    /// The engine fetches only what it already knows changed (from a push, or the app coming to the front), so its
    /// fetch while the app stays in front never reaches the server, and pushes can be late or missing. This asks
    /// for Boaz's zone itself, from a change token of its own; changes the engine fetches again apply as no-ops.
    private func fetchZoneDirectly(_ engine: CKSyncEngine) async throws {
        var token = store.syncSetting(BoazStore.directFetchTokenKey).flatMap { Data(base64Encoded: $0) }
            .flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        var moreComing = true
        while moreComing {
            let changes: (modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>],
                          deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool)
            do {
                changes = try await engine.database.recordZoneChanges(inZoneWith: SyncMapping.zoneID, since: token)
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                token = nil
                continue
            } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
                // No zone yet (the engine creates it) or the user deleted it (the engine's fetch handles that).
                return
            } catch let error as CKError where [.networkUnavailable, .networkFailure, .serviceUnavailable,
                                                .requestRateLimited, .zoneBusy].contains(error.code) {
                // Offline or busy: the next check tries again, and the engine reports its own failures.
                return
            }
            guard engine === self.engine else { return }
            let modified = changes.modificationResultsByID.values.compactMap { try? $0.get().record }
            let requeue = try await store.applyServerChanges(modified: modified, deleted: changes.deletions.map(\.recordID))
            guard engine === self.engine else { return }
            engine.state.add(pendingRecordZoneChanges: requeue.compactMap(\.engineChange))
            token = changes.changeToken
            moreComing = changes.moreComing
            if let data = try? NSKeyedArchiver.archivedData(withRootObject: changes.changeToken, requiringSecureCoding: true) {
                try? store.setSyncSetting(data.base64EncodedString(), for: BoazStore.directFetchTokenKey)
            }
        }
        // Everything the server has is here now. A failure leaves the library as it was, so the upload still goes ahead.
        do { try await store.repairSpaces() } catch { report(error) }
    }

    /// After the user deleted Boaz's iCloud data, sync stays off until they ask; this uploads this device's whole
    /// library again. Does nothing otherwise.
    public func resumeAfterPurge() async {
        guard store.syncSetting(BoazStore.cloudPurgedKey) != nil else { return }
        do {
            try store.setSyncSetting(nil, for: BoazStore.cloudPurgedKey)
            try store.queueAllForUpload()
        } catch { return report(error) }
        status = .idle
        await start()
    }

    /// Stops syncing. Local data and sync state are kept.
    public func stop() {
        queueTask?.cancel()
        queueTask = nil
        if let accountObserver { NotificationCenter.default.removeObserver(accountObserver) }
        accountObserver = nil
        engine = nil
        status = .idle
    }

    // MARK: Engine lifecycle

    /// `uploadAll`: this is the first account this library syncs with, so every local record goes up.
    private func startEngine(database: CKDatabase, uploadAll: Bool) {
        var saved = store.loadSyncEngineState()
        // A build that predates a record type skipped its records, and its saved state moved past them (a Mac before
        // 0.5.0 never kept iPhone page summaries). A build that syncs more types starts once without that state, so
        // its first fetch brings the whole zone.
        let types = SyncRecordType.allCases.map(\.rawValue).joined(separator: ",")
        if saved != nil, store.syncSetting(BoazStore.syncedTypesKey) != types {
            Self.log.notice("This build syncs more record types: fetching everything again")
            try? store.clearSyncEngineState()
            saved = nil
        }
        try? store.setSyncSetting(types, for: BoazStore.syncedTypesKey)
        var configuration = CKSyncEngine.Configuration(database: database, stateSerialization: saved, delegate: self)
        configuration.automaticallySync = true
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        startedFresh = saved == nil
        if saved == nil {
            if uploadAll { reuploadEverything(engine) } else { addZone(engine) }
        }
        status = .idle
        // The engine's own launch fetch doesn't reach the server, so changes made elsewhere while this app was
        // closed would wait for the next push. Catch up once it's running.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            await self?.syncNow()
        }

        Task { [store] in
            do { try await store.purgeTombstones() } catch {
                Self.log.error("Tombstone purge failed: \(error, privacy: .public)")
            }
        }

        queueTask?.cancel()
        let store = store
        queueTask = Task { [weak self] in
            do {
                for try await queue in store.pendingSyncChangeUpdates() { self?.hand(queue) }
            } catch {
                Self.log.error("Pending queue observation ended: \(error, privacy: .public)")
            }
        }
    }

    private func tearDownEngine() {
        queueTask?.cancel()
        queueTask = nil
        engine = nil
    }

    /// Hands queued local changes to the engine (it de-duplicates by record, we drop the opposite operation).
    private func hand(_ queue: [SyncPendingChange]) {
        guard let engine else { return }
        let existing = Set(engine.state.pendingRecordZoneChanges)
        var add: [CKSyncEngine.PendingRecordZoneChange] = [], remove: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in queue {
            guard let id = change.cloudRecordID else { continue }
            if let type = SyncRecordType(rawValue: change.recordType), refusedTypes.contains(type) { continue }
            let wanted: CKSyncEngine.PendingRecordZoneChange = change.isDeletion ? .deleteRecord(id) : .saveRecord(id)
            let opposite: CKSyncEngine.PendingRecordZoneChange = change.isDeletion ? .saveRecord(id) : .deleteRecord(id)
            if !existing.contains(wanted) { add.append(wanted) }
            if existing.contains(opposite) { remove.append(opposite) }
        }
        if !remove.isEmpty { engine.state.remove(pendingRecordZoneChanges: remove) }
        if !add.isEmpty { engine.state.add(pendingRecordZoneChanges: add) }
    }

    private func observeAccountChanges() {
        guard accountObserver == nil else { return }
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in
                guard let self, self.engine == nil else { return }
                await self.start()
            }
        }
    }

    /// Queues every local record (keeping change tags and merge bases) and the zone.
    private func reuploadEverything(_ engine: CKSyncEngine) {
        do {
            try store.queueAllForUpload()
            Self.log.notice("Queued \((try? self.store.pendingSyncChanges().count) ?? 0, privacy: .public) records for upload")
        } catch { report(error) }
        addZone(engine)
    }

    private func addZone(_ engine: CKSyncEngine) {
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncMapping.zoneID))])
    }

    /// Another account took over: drop the previous account's library and sync state, then start from the
    /// starter space; this account's library arrives with the first fetch.
    private func startClean() throws {
        Self.log.notice("iCloud account changed: clearing the previous account's library")
        try store.deleteSyncedLibrary()
        // Something to browse in until the fetch lands, kept off the upload queue: this account's own library
        // (which may have dropped Personal) wins.
        try StarterLibrary.seedIfEmpty(store)
        try store.resetSyncState(reuploadAll: false)
    }

    static let purgedMessage = "Boaz's iCloud data was deleted, so sync is off. Choose Sync Now to upload this library again."

    private func report(_ error: any Error) {
        Self.log.error("Sync error: \(error, privacy: .public)")
        status = .error(error.localizedDescription)
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudKitSync: CKSyncEngineDelegate {
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            do { try await store.saveSyncEngineState(update.stateSerialization) } catch { report(error) }

        case .accountChange(let change):
            Self.log.notice("Account change: \(String(describing: change.changeType), privacy: .public)")
            switch change.changeType {
            case .signIn:
                // A fresh engine already queued what this account gets (`checkAccountAndStart`).
                guard !startedFresh else { startedFresh = false; break }
                reuploadEverything(syncEngine)
            case .signOut:
                // Keep local data and stop. Nothing is queued for the next account: `checkAccountAndStart` re-fetches
                // for the same Apple ID and starts clean for a different one.
                do { try store.clearSyncEngineState() } catch { report(error) }
                tearDownEngine()
                status = .noAccount
            case .switchAccounts:
                // A different Apple ID: the restart sees the stored account differ and starts this device clean,
                // so the previous account's library is never uploaded.
                tearDownEngine()
                Task { await start() }
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == SyncMapping.zoneID {
                switch deletion.reason {
                case .purged:
                    // The user deleted Boaz's iCloud data in Settings: keep local data, drop everything pending and
                    // stop, so nothing (not even a partial library) reappears until they choose Sync Now.
                    syncEngine.state.remove(pendingRecordZoneChanges: syncEngine.state.pendingRecordZoneChanges)
                    syncEngine.state.remove(pendingDatabaseChanges: syncEngine.state.pendingDatabaseChanges)
                    do {
                        try store.resetSyncState(reuploadAll: false)
                        try store.setSyncSetting("1", for: BoazStore.cloudPurgedKey)
                    } catch { report(error) }
                    tearDownEngine()
                    status = .error(Self.purgedMessage)
                    return
                default:
                    // Zone deleted or end-to-end keys reset: forget its change tags, recreate it and upload this
                    // device's copy.
                    do { try store.resetSyncState(reuploadAll: true) } catch { report(error) }
                    addZone(syncEngine)
                }
            }

        case .fetchedRecordZoneChanges(let changes):
            do {
                let requeue = try await store.applyServerChanges(modified: changes.modifications.map(\.record),
                                                           deleted: changes.deletions.map(\.recordID))
                syncEngine.state.add(pendingRecordZoneChanges: requeue.compactMap(\.engineChange))
            } catch {
                // Couldn't store them (e.g. the database is suspended in the background). The engine has already
                // moved past these changes, so drop it before its state is saved; the next start re-fetches from
                // the last saved state. Local edits stay queued in `syncPending`.
                report(error)
                tearDownEngine()
            }

        case .sentRecordZoneChanges(let sent):
            await handleSent(sent, engine: syncEngine)

        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves { report(failure.error) }

        case .willFetchChanges, .willSendChanges:
            status = .syncing

        case .didFetchChanges, .didSendChanges:
            if case .syncing = status { status = .upToDate(.now) }
            // Everything the server had is here now, so an empty starter space can tell it isn't needed.
            if case .didFetchChanges = event { _ = try? await StarterLibrary.retireUnusedStarterSpace(store) }

        case .didFetchRecordZoneChanges(let fetch):
            if let error = fetch.error { report(error) }

        case .willFetchRecordZoneChanges:
            break

        @unknown default:
            Self.log.notice("Unhandled sync event: \(String(describing: event), privacy: .public)")
        }
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                          syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        let store = store
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
            try? store.cloudRecord(for: recordID)
        }
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) async {
        var requeue: [CKSyncEngine.PendingRecordZoneChange] = []
        var conflicts: [CKRecord] = [], unknown: [CKRecord.ID] = []
        var needsZone = false
        do {
            requeue += try await store.didSave(serverRecords: sent.savedRecords).compactMap(\.engineChange)
            let goneAnyway = sent.failedRecordDeletes.filter { $0.value.code == .unknownItem }.map(\.key)
            try await store.didDelete(recordIDs: sent.deletedRecordIDs + goneAnyway)
        } catch { report(error) }

        let saved = Set(sent.savedRecords.compactMap { SyncMapping.parse($0.recordID)?.type })
        if !refusedTypes.isDisjoint(with: saved) { refusedTypes.subtract(saved) }
        for failure in sent.failedRecordSaves {
            let id = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                if let server = failure.error.serverRecord { conflicts.append(server) }
            case .zoneNotFound:
                needsZone = true
                unknown.append(id)
            case .unknownItem:
                unknown.append(id)
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                 .operationCancelled, .requestRateLimited:
                break // The engine retries these itself.
            case .quotaExceeded:
                status = .error("iCloud storage is full.")
            default:
                if let type = SyncMapping.parse(id)?.type, Self.isMissingSchema(failure.error, for: type) {
                    Self.log.notice("\(type.rawValue, privacy: .public) upload refused: \(failure.error, privacy: .public)")
                    refusedTypes.insert(type)
                    sendFailures.refusedSaves.insert(id)
                } else {
                    report(failure.error)
                }
            }
        }
        do {
            if !unknown.isEmpty {
                try await store.clearSystemFields(unknown)
                requeue += unknown.map { .saveRecord($0) }
            }
            if !conflicts.isEmpty {
                requeue += try await store.applyServerChanges(modified: conflicts).compactMap(\.engineChange)
            }
        } catch { report(error) }
        for (id, error) in sent.failedRecordDeletes where error.code != .unknownItem {
            sendFailures.hasFailedDeletes = true
            Self.log.error("Delete of \(id.recordName, privacy: .private) failed: \(error, privacy: .public)")
        }
        if needsZone { engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncMapping.zoneID))]) }
        if !requeue.isEmpty { engine.state.add(pendingRecordZoneChanges: requeue) }
    }
}
