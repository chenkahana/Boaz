#if BOAZ_CHROMIUM
import Foundation
import BoazKit

/// Reads Arc's installed-extension metadata, independently for each local profile.
/// Executable files, storage and permission grants are never copied across browsers.
nonisolated enum ArcExtensionImporter {
    struct Item: Identifiable, Sendable {
        let id: String
        let name: String
        let enabled: Bool
    }
    struct Group: Identifiable, Sendable {
        let id: String
        let name: String
        var items: [Item] = []
        var issues: [String] = []
    }

    static func read(folder: URL, snapshot: ArcSnapshot) -> [Group] {
        snapshot.profileDirectories.sorted { $0.key < $1.key }.compactMap { profileID, directory in
            guard snapshot.localProfileDirectories.contains(directory), !directory.isEmpty,
                  !directory.contains("/"), !directory.contains("..") else { return nil }
            var group = Group(id: profileID, name: snapshot.profiles.first { $0.id == profileID }?.name ?? directory)
            let profile = folder.appending(path: "User Data/\(directory)", directoryHint: .isDirectory)
            var settings: [String: [String: Any]] = [:]
            for file in ["Preferences", "Secure Preferences"] {
                let url = profile.appending(path: file)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                do {
                    let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
                    guard let root else { throw CocoaError(.fileReadCorruptFile) }
                    let entries = (root["extensions"] as? [String: Any])?["settings"] as? [String: [String: Any]] ?? [:]
                    settings.merge(entries) { _, secure in secure }
                } catch {
                    group.issues.append("\(group.name): could not read Arc's \(file).")
                }
            }
            for (id, entry) in settings.sorted(by: { $0.key < $1.key }) {
                guard id.utf8.count == 32, id.utf8.allSatisfy({ (97...112).contains($0) }),
                      let manifest = entry["manifest"] as? [String: Any],
                      manifest["app"] == nil else { continue }
                // Components belong to Arc itself, not to the user's extension collection.
                let location = entry["location"] as? Int
                guard location != 5, location != 10 else { continue }
                let storedName = manifest["name"] as? String ?? id
                let name = storedName.hasPrefix("__MSG_") ? id : storedName
                guard entry["from_webstore"] as? Bool == true, location == 1 else {
                    group.issues.append("\(group.name): \(name) needs manual installation from its original source.")
                    continue
                }
                let reasons = entry["disable_reasons"]
                let disabled = (reasons as? [Int])?.isEmpty == false || (reasons as? Int ?? 0) != 0 || entry["state"] as? Int == 0
                group.items.append(Item(id: id, name: name, enabled: !disabled))
            }
            return group
        }
    }
}
#endif
