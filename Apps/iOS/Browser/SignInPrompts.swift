import SwiftUI

/// Sign-ins that sites ask the browser for (HTTP 401: routers, staging sites, intranets), one prompt at a time per tab.
@MainActor @Observable
final class SignInPrompts {
    struct Request: Identifiable {
        let id = UUID()
        let tabID: String
        let host: String
        let isSecure: Bool
        /// The last name and password were refused.
        let isRetry: Bool
        fileprivate let key: String
        fileprivate var waiting: [CheckedContinuation<URLCredential?, Never>] = []
    }

    private var requests: [Request] = []
    /// What the user cancelled, by tab, until its page loads again: a page's images would each ask once more.
    @ObservationIgnored private var declined: [String: Set<String>] = [:]

    func current(for tabID: String) -> Request? { requests.first { $0.tabID == tabID } }

    static func handles(_ space: URLProtectionSpace) -> Bool {
        !space.isProxy() && [NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTTPBasic,
                             NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
            .contains(space.authenticationMethod)
    }

    /// The name and password for `challenge`, asked for once however many of the page's requests need it. Nil when the
    /// user cancels or the tab closes.
    func credential(for challenge: URLAuthenticationChallenge, tabID: String) async -> URLCredential? {
        let space = challenge.protectionSpace
        let site = "\(space.protocol ?? "")://\(space.host):\(space.port) \(space.realm ?? "")"
        guard declined[tabID]?.contains(site) != true else { return nil }
        return await withCheckedContinuation { continuation in
            if let index = requests.firstIndex(where: { $0.tabID == tabID && $0.key == site }) {
                requests[index].waiting.append(continuation)
            } else {
                requests.append(Request(tabID: tabID, host: space.host, isSecure: space.receivesCredentialSecurely,
                                        isRetry: challenge.previousFailureCount > 0, key: site, waiting: [continuation]))
            }
        }
    }

    func answer(_ id: UUID, name: String, password: String) {
        finish(id, with: URLCredential(user: name, password: password, persistence: .forSession))
    }

    func cancel(_ id: UUID) {
        if let request = requests.first(where: { $0.id == id }) { declined[request.tabID, default: []].insert(request.key) }
        finish(id, with: nil)
    }

    /// The tab goes to a page anew, or closes: the page before it no longer waits for an answer.
    func leavePage(in tabID: String) {
        declined[tabID] = nil
        for request in requests where request.tabID == tabID { finish(request.id, with: nil) }
    }

    private func finish(_ id: UUID, with credential: URLCredential?) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        requests.remove(at: index).waiting.forEach { $0.resume(returning: credential) }
    }
}

/// The prompt over the tab whose page asks. A tab in the background waits with its question.
struct SignInPrompt: View {
    @Environment(AppModel.self) private var model
    let tabID: String

    var body: some View {
        if let request = model.signInPrompts.current(for: tabID) {
            SignInAlert(request: request).id(request.id)
        }
    }
}

private struct SignInAlert: View {
    @Environment(AppModel.self) private var model
    let request: SignInPrompts.Request
    @State private var shown = false
    @State private var name = ""
    @State private var password = ""

    var body: some View {
        Color.clear
            .onAppear { shown = true }
            .alert("Sign in to \(request.host)", isPresented: $shown) {
                // One-time codes, or iOS offers to save each answer, a refused one too, as Boaz's own password.
                TextField("Name", text: $name).textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.oneTimeCode)
                Button("Cancel", role: .cancel) { model.signInPrompts.cancel(request.id) }
                Button("Sign In") { model.signInPrompts.answer(request.id, name: name, password: password) }
            } message: {
                Text(message)
            }
    }

    private var message: String {
        [request.isRetry ? "That name or password didn\u{2019}t work." : nil,
         request.isSecure ? nil : "Your password will be sent without encryption."]
            .compactMap(\.self).joined(separator: " ")
    }
}
