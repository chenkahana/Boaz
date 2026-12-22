import CloudKit
import Foundation
import Testing
@testable import BoazKit

/// Which failed sends leave sync "Up to date" (#208): only those where iCloud refused types its schema lacks.
@Suite("CloudKit refusals")
struct CloudSyncRefusalTests {
    private let refused: Set<SyncRecordType> = [.spaceRoute, .pageSummary]
    private let route = SyncMapping.recordID(.spaceRoute, "r1")
    private let summary = SyncMapping.recordID(.pageSummary, "s1")

    private func partialFailure(_ items: [CKRecord.ID: CKError.Code]) -> CKError {
        CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: items.mapValues { CKError($0) }])
    }

    @Test func refusedTypesAloneAreNotAnError() {
        #expect(CloudKitSync.isOnlyRefusals(partialFailure([route: .invalidArguments]), refused: refused))
        #expect(CloudKitSync.isOnlyRefusals(partialFailure([route: .invalidArguments, summary: .serverRejectedRequest]),
                                            refused: refused))
    }

    @Test func anyOtherFailedRecordStillReports() {
        let tab = SyncMapping.recordID(.sidebarItem, "t1")
        #expect(!CloudKitSync.isOnlyRefusals(partialFailure([route: .invalidArguments, tab: .invalidArguments]), refused: refused))
        #expect(!CloudKitSync.isOnlyRefusals(partialFailure([summary: .invalidArguments]), refused: [.spaceRoute]))
    }

    @Test(arguments: [CKError.Code.quotaExceeded, .networkFailure, .notAuthenticated, .serverRecordChanged])
    func errorsWithTheirOwnHandlingStillReport(code: CKError.Code) {
        #expect(!CloudKitSync.isOnlyRefusals(partialFailure([route: code]), refused: refused))
    }

    @Test func errorsThatNameNoRefusedRecordStillReport() {
        #expect(!CloudKitSync.isOnlyRefusals(partialFailure([:]), refused: refused))
        #expect(!CloudKitSync.isOnlyRefusals(CKError(.partialFailure), refused: refused))
        #expect(!CloudKitSync.isOnlyRefusals(CKError(.networkFailure), refused: refused))
        #expect(!CloudKitSync.isOnlyRefusals(CancellationError(), refused: refused))
    }
}
