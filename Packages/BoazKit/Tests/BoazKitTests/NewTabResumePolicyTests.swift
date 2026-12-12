import Foundation
import Testing
@testable import BoazKit

@Suite("New-tab resume reasons")
struct NewTabResumePolicyTests {
    private typealias Policy = NewTabResumePolicy
    private let window = UUID()
    private let session = UUID()

    private func context(window: UUID? = nil, session: UUID? = nil, space: String? = "work", profile: String? = "p1",
                         active: String? = "active", allowed: Bool = true) -> Policy.Context? {
        Policy.Context(windowID: window ?? self.window, sessionID: session ?? self.session, spaceID: space,
                       profileID: profile, activeTabID: active, isRegularUntypedNewTab: allowed)
    }

    private func tab(_ id: String, space: String? = "work", profile: String = "p1",
                     url: String? = "https://studio.example/doc", resident: Bool = true) -> Policy.Candidate {
        .init(tabID: id, spaceID: space, profileID: profile, url: url.flatMap { URL(string: $0) },
              hasResidentPage: resident)
    }

    @Test func noCandidateReadsOutsideTheEligibleCommand() {
        for disallowed in [context(allowed: false), context(space: nil), context(profile: nil), context(space: "")] {
            #expect(disallowed == nil)
            #expect(Policy.reasons(in: disallowed) { Issue.record("Unexpected candidate read"); return [] }.isEmpty)
        }
    }

    @Test func keepsOrderAndCapsReasonsWithoutChangingExistingRows() {
        let source = [tab("q", resident: false), tab("c"), tab("b", url: "https://studio.example/other"),
                      tab("a", url: "https://studio.example/third"), tab("z", url: "https://studio.example/fourth")]
        #expect(Policy.reasons(in: context()) { source }.map(\.tabID) == ["c", "b", "a"])
        #expect(source.map(\.tabID) == ["q", "c", "b", "a", "z"])
        #expect(Policy.reasons(in: context()) { [] }.isEmpty)
    }

    @Test func scopesBeforeDeduplicationAndTreatsFragmentsAsTheSamePage() {
        let source = [tab("otherProfile", profile: "p2"), tab("otherSpace", space: "personal"),
                      tab("favorite", space: nil), tab("private", profile: "incognito"), tab("active"),
                      tab("otherWindow", resident: false), tab("local"),
                      tab("fragment", url: "https://studio.example/doc#more"),
                      tab("query", url: "https://studio.example/doc?q=notes")]
        #expect(Policy.reasons(in: context()) { source }.map(\.tabID) == ["local", "query"])
    }

    @Test func excludesNonWebAndMissingDestinations() {
        let source = [tab("missing", url: nil), tab("internal", url: "about:blank"),
                      tab("file", url: "file:///tmp/document.pdf"), tab("no-host", url: "https:///doc"),
                      tab("web", url: "http://studio.example/doc")]
        #expect(Policy.reasons(in: context()) { source }.map(\.tabID) == ["web"])
    }

    @Test func staleContextNeverLooksUpATarget() throws {
        let reason = try #require(Policy.reasons(in: context()) { [tab("target")] }.first)
        for wrong in [context(window: UUID()), context(session: UUID()), context(space: "personal"),
                      context(profile: "other"), context(active: "target"), context(allowed: false)] {
            #expect(!Policy.canActivate(reason, in: wrong) { _ in Issue.record("Stale lookup"); return nil })
        }
    }

    @Test func validatesOriginalTabAndAddressAtActivation() throws {
        let reason = try #require(Policy.reasons(in: context()) { [tab("target")] }.first)
        #expect(Policy.canActivate(reason, in: context()) { $0 == "target" ? tab("target") : nil })
        for stale in [nil, tab("sameURLButDifferentTab"), tab("target", url: "https://studio.example/renavigated"),
                      tab("target", resident: false), tab("target", profile: "p2"), tab("target", space: "other")] {
            #expect(!Policy.canActivate(reason, in: context()) { _ in stale })
        }
    }
}
