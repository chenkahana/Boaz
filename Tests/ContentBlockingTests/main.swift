// `make content-blocking-test`: the bundled content blocker (Apps/Browser/ContentBlocking.swift) matches the
// generator's lock and compiles in WebKit, compiled without the app. Argument: the repository root.
import CryptoKit
import Foundation
import WebKit

var failures = 0
@MainActor func check(_ condition: Bool, _ name: String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL line \(line): \(name)") }
}

let repo = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let bundled = repo.appendingPathComponent("Apps/Browser/content_blocker.json")
let lockURL = repo.appendingPathComponent("Tools/chromium/webkit-rules/webkit-rules.lock.json")

// The file is exactly what build-webkit-rules.py produced from the pinned rules.txt.
func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
let data = try! Data(contentsOf: bundled)
let sha = digest(data)
let lock = try! JSONSerialization.jsonObject(with: Data(contentsOf: lockURL)) as! [String: Any]
let result = lock["result"] as! [String: Any]
// Those are the rules Chromium builds with: a new pin needs `build-webkit-rules.py` run again.
let assets = try! Data(contentsOf: repo.appendingPathComponent("Tools/chromium/adblock/assets.lock.json"))
check(digest(assets) == lock["assets_lock_sha256"] as? String, "webkit-rules.lock.json is for Chromium's pinned rules")
check(sha == result["output_sha256"] as? String, "content_blocker.json matches webkit-rules.lock.json")
let rules = try! JSONSerialization.jsonObject(with: data) as! [Any]
check(rules.count == result["webkit_rules"] as? Int, "rule count matches the lock")
check(rules.count <= 150_000, "within WebKit's per-list rule limit")

// WebKit accepts what the app compiles: the bundled file after webKitCompatible, and Boaz's own host list.
let storeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("content-blocking-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: storeDirectory) }
let store: WKContentRuleListStore? = WKContentRuleListStore(url: storeDirectory)
check(store != nil, "a rule list store opens")

if let store {
    let prepared = ContentBlocking.webKitCompatible(bundled)
    check(prepared != nil, "webKitCompatible reads the bundled file")
    if let prepared {
        let kept = (try? JSONSerialization.jsonObject(with: Data(prepared.utf8)) as? [Any])?.count ?? -1
        print("content_blocker.json: \(rules.count) rules bundled, \(kept) kept by webKitCompatible")
        let start = Date()
        do {
            let list: WKContentRuleList? = try await store.compileContentRuleList(
                forIdentifier: "BoazContentBlockerTest", encodedContentRuleList: prepared)
            check(list != nil, "the bundled list compiles")
            print(String(format: "content_blocker.json: compiled in %.1f s on this machine", Date().timeIntervalSince(start)))
        } catch {
            check(false, "the bundled list compiles: \(error)")
        }
    }
    do {
        let own: WKContentRuleList? = try await store.compileContentRuleList(
            forIdentifier: "BoazAdBlockTest", encodedContentRuleList: ContentBlocking.ruleListJSON)
        check(own != nil, "Boaz's own host list compiles")
    } catch {
        check(false, "Boaz's own host list compiles: \(error)")
    }
}

print(failures == 0 ? "ContentBlocking: all checks passed" : "ContentBlocking: \(failures) failed")
exit(failures == 0 ? 0 : 1)
