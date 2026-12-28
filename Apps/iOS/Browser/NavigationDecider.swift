import BoazKit
import UIKit
import WebKit

/// Per-page navigation policy: detects non-renderable responses (routed to `Downloads` instead of
/// failing to load), reports back/forward navigations so the browser can fire a haptic at the
/// edge-swipe commit point, and applies the page settings menu's per-host desktop site and pop-up choices.
struct BoazNavigationDecider: WebPage.NavigationDeciding {
    let isPrivate: Bool
    /// The page this decides for. It's created with the decider, so it's looked up rather than held.
    let page: @MainActor () -> WebPage?
    let onBackForward: @MainActor () -> Void
    /// Called on each decision, so the page's first navigation sets up its pop-up host (`PagePopups`) before any of
    /// its scripts run.
    let hostPopups: @MainActor () -> Void
    let onDownload: @MainActor (URLResponse) -> Void
    /// A PDF the page opened (a link, a download button, a `blob:` URL; the response doesn't say which frame, so a PDF in a frame opens here too): Boaz's own viewer shows it, because WebKit's
    /// in-page one has no Save, Share or Print.
    let onPDF: @MainActor (URLResponse) -> Void
    let onExternalLinkFailure: @MainActor () -> Void
    /// A script-opened window the site's settings blocked: reported so the block is never invisible.
    let onPopupBlocked: @MainActor (URL?) -> Void
    /// The site wants a name and password before it answers (HTTP 401).
    let onSignIn: @MainActor (URLAuthenticationChallenge) async -> URLCredential?
    /// The page itself goes somewhere, or loads again.
    let onPageLoad: @MainActor () -> Void
    /// The HTTP method of the latest main-frame navigation. A PDF that a form POST returned can't be fetched again
    /// (the same request would be a GET without the form), so WebKit keeps showing it.
    private let lastMethod = NavigationMethod()

    @MainActor private final class NavigationMethod { var value = "GET" }

    @MainActor
    func decidePolicy(for action: WebPage.NavigationAction,
                       preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        hostPopups()
        if action.target?.isMainFrame != false { lastMethod.value = (action.request.httpMethod ?? "GET").uppercased() }
        if action.navigationType == .backForward { onBackForward() }
        // A pop-up is decided by the page that opened it: its destination is often a sign-in host the user has
        // never set anything for. A script-opened window (no target frame) has nowhere else to go — Boaz has no
        // separate window for it — so it navigates this tab in place unless the opener's site blocks pop-ups.
        if action.target == nil, action.navigationType == .other,
           PageSettings.settings(for: page()?.url, isPrivate: isPrivate).popups == .block {
            onPopupBlocked(action.request.url)
            return .cancel
        }
        if action.target?.isMainFrame != false, let url = action.request.url,
           let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                // An App Store address (a link, a badge, a redirect or a pop-up) opens the App Store app, whatever the
                // site's Open in Apps setting says; if the system can't, Boaz loads the page.
                if Self.isAppStoreAddress(url), ![.backForward, .reload].contains(action.navigationType),
                   let store = Self.appStoreURL(for: url), await UIApplication.shared.open(store) {
                    return .cancel
                }
                // A tapped link may leave Boaz for the site's app (a universal link) only when it leaves the
                // site the page is on and the destination's settings allow it; otherwise Boaz loads the page
                // itself. A site's own navigation stays here: Google's "did you mean" is a link to /search on
                // the page's own host, and the Google app claims that path, so handing it over opened the app
                // instead of running the search (#353).
                if action.navigationType == .linkActivated,
                   PageSettings.settings(for: url, isPrivate: isPrivate).appLinks == .allow,
                   !SiteIdentity.isSameSite(url, page()?.url),
                   await UIApplication.shared.open(url, options: [.universalLinksOnly: true]) {
                    return .cancel
                }
            } else if !["about", "blob", "data", "file", "javascript"].contains(scheme) {
                if await UIApplication.shared.open(url) == false { onExternalLinkFailure() }
                return .cancel
            }
        }
        // Desktop or mobile site follows the destination, so it's right on a tab's first load and when a link
        // leaves the site.
        if action.target?.isMainFrame != false {
            let host = action.request.url?.host()
            preferences.preferredContentMode =
                PageSettings.settings(forHost: host, isPrivate: isPrivate).desktopSite ? .desktop : .recommended
            page()?.customUserAgent = PageSettings.userAgent(forHost: host, isPrivate: isPrivate)
            if action.target?.isMainFrame == true { onPageLoad() }
        }
        return .allow
    }

    @MainActor
    func decideAuthenticationChallengeDisposition(
        for challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard SignInPrompts.handles(challenge.protectionSpace), let credential = await onSignIn(challenge) else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, credential)
    }

    /// The App Store's own web addresses, the ones the App Store app is the destination of.
    static func isAppStoreAddress(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return host == "apps.apple.com" || host == "itunes.apple.com" || host == "appstore.com"
            || host == "testflight.apple.com"
    }

    /// `itms-apps://` goes straight to the App Store app; TestFlight and short links keep their https form.
    static func appStoreURL(for url: URL) -> URL? {
        guard let host = url.host()?.lowercased(), host == "apps.apple.com" || host == "itunes.apple.com",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.scheme = "itms-apps"
        return parts.url
    }

    @MainActor
    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        if response.response.mimeType?.lowercased() == "application/pdf" {
            // A form POST's PDF can't be replayed, so WebKit keeps showing it.
            if lastMethod.value != "GET" { return .allow }
            onPDF(response.response)
            return .cancel
        }
        guard !response.canShowMimeType else { return .allow }
        onDownload(response.response)
        return .cancel
    }
}
