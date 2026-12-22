import CloudKit
import Foundation
import Testing
@testable import BoazKit

/// Which failed sends leave sync "Up to date" (#208): only those where iCloud refused types its schema lacks.
@Suite("CloudKit refusals")
struct CloudSyncRefusalTests {
    private let route = SyncMapping.recordID(.spaceRoute, "r1")
    private let summary = SyncMapping.recordID(.pageSummary, "s1")

    private func partialFailure(_ items: [CKRecord.ID: CKError.Code]) -> CKError {
        CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: items.mapValues { CKError($0) }])
    }

    private func serverError(_ message: String, code: CKError.Code = .invalidArguments) -> CKError {
        CKError(code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    @Test func onlyTheMissingTypeMessageIsARefusal() {
        let missing = serverError("Cannot create new type SpaceRoute in production schema")
        #expect(CloudKitSync.isMissingSchema(missing, for: .spaceRoute))
        #expect(!CloudKitSync.isMissingSchema(missing, for: .pageSummary))
        #expect(!CloudKitSync.isMissingSchema(serverError("Cannot create new type SidebarItem in production schema"),
                                              for: .sidebarItem))
    }

    @Test(arguments: [CKError.Code.internalError, .invalidArguments, .serverRejectedRequest, .permissionFailure,
                      .quotaExceeded, .networkFailure])
    func unexpectedErrorsOnARefusableTypeAreNotRefusals(code: CKError.Code) {
        #expect(!CloudKitSync.isMissingSchema(CKError(code), for: .spaceRoute))
        #expect(!CloudKitSync.isMissingSchema(serverError("Something else", code: code), for: .spaceRoute))
    }

    @Test func onlyTheExactRefusedSavesAreNotAnError() {
        let failures = CloudKitSync.SendFailures(refusedSaves: [route, summary])
        #expect(failures.explain(partialFailure([route: .invalidArguments])))
        #expect(failures.explain(partialFailure([route: .invalidArguments, summary: .invalidArguments])))
        // Another record of a refused type failed for its own reason.
        let other = SyncMapping.recordID(.spaceRoute, "r2")
        #expect(!failures.explain(partialFailure([route: .invalidArguments, other: .internalError])))
        #expect(!failures.explain(partialFailure([other: .internalError])))
    }

    @Test func aFailedDeleteNextToARefusedSaveStillReports() {
        let deleted = SyncMapping.recordID(.pageSummary, "s2")
        // Whether or not CloudKit lists the delete in the error it throws.
        #expect(!CloudKitSync.SendFailures(refusedSaves: [summary])
            .explain(partialFailure([summary: .invalidArguments, deleted: .serverRejectedRequest])))
        #expect(!CloudKitSync.SendFailures(refusedSaves: [summary], hasFailedDeletes: true)
            .explain(partialFailure([summary: .invalidArguments])))
    }

    @Test func errorsThatNameNoRefusedSaveStillReport() {
        let failures = CloudKitSync.SendFailures(refusedSaves: [route])
        #expect(!failures.explain(partialFailure([:])))
        #expect(!failures.explain(CKError(.partialFailure)))
        #expect(!failures.explain(CKError(.networkFailure)))
        #expect(!failures.explain(CancellationError()))
        #expect(!CloudKitSync.SendFailures().explain(partialFailure([route: .invalidArguments])))
    }
}
