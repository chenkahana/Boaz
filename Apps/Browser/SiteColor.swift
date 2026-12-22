import SwiftUI
import WebKit

/// A site's own color, which the iPhone's chrome takes on. Comes from the page's `theme-color` for the
/// current appearance, else the background of whatever spans the top of the viewport: a header bar, or the page.
struct SiteColor: Hashable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Above this luminance black text out-contrasts white (where the two WCAG contrast ratios cross).
    var isLight: Bool { luminance > 0.179 }

    /// The appearance whose text and glass stay legible on the color.
    var colorScheme: ColorScheme { isLight ? .light : .dark }

    /// Text and icons drawn on the color.
    var foreground: Color { isLight ? .black.opacity(0.82) : .white }
}

/// The page's own background color along each edge of the viewport, which the screen's edges around the page
/// (safe areas, the camera strip, the fold) take on so the page seems to run under them. White pages get white.
struct SiteEdges: Hashable {
    /// `theme-color` for the current appearance, else what's under the top edge.
    let top: SiteColor
    let bottom: SiteColor
    /// The page's own background (its page-sized wrappers, `body`, `html`), behind the rail. Unlike what's under the right-hand edge,
    /// it doesn't change while scrolling past differently colored cards and sections.
    let page: SiteColor
    /// The page's own background along its left edge, where the Mac's open tab meets it. Read only by the Mac
    /// (`sampleLeftEdge`); `page` elsewhere.
    let left: SiteColor

    /// Incognito's chrome on iPhone: a fixed dark violet in place of the page's colors, so a private tab never looks
    /// like a normal one (the Mac's Incognito window uses the same violet).
    static let incognito = SiteEdges([41, 31, 77, 41, 31, 77, 41, 31, 77])!

    /// The crossfade as the colors change (navigating, scrolling into a differently colored section).
    static func fade(reduceMotion: Bool) -> Animation { .easeInOut(duration: reduceMotion ? 0.15 : 0.25) }

    /// From the sampler's flat array: top, bottom and page `r, g, b` (0–255), then optionally the left edge's.
    init?(_ components: [Double]) {
        guard components.count == 9 || components.count == 12 else { return nil }
        func color(_ i: Int) -> SiteColor {
            SiteColor(red: components[i] / 255, green: components[i + 1] / 255, blue: components[i + 2] / 255)
        }
        top = color(0)
        bottom = color(3)
        page = color(6)
        left = components.count == 12 ? color(9) : page
    }

    // MARK: Cache

    /// Per page (a site's pages differ), then per host for a page not seen yet. Kept in memory only, for the 300
    /// most recent of each.
    private static var pages: [String: SiteEdges] = [:]
    private static var hosts: [String: SiteEdges] = [:]
    private static var recency: [String] = []
    private static var hostRecency: [String] = []

    static func cached(for url: URL?) -> SiteEdges? {
        guard let url else { return nil }
        return pages[pageKey(url)] ?? url.host().flatMap { hosts[$0] }
    }

    static func remember(_ edges: SiteEdges, for url: URL) {
        let key = pageKey(url)
        if pages.updateValue(edges, forKey: key) == nil {
            recency.append(key)
            if recency.count > 300 { pages[recency.removeFirst()] = nil }
        }
        if let host = url.host(), hosts.updateValue(edges, forKey: host) == nil {
            hostRecency.append(host)
            if hostRecency.count > 300 { hosts[hostRecency.removeFirst()] = nil }
        }
    }

    private static func pageKey(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.string ?? url.absoluteString
    }

    // MARK: Live sampling

    static let messageName = "boazSiteEdges"

    /// Samples once the document is ready, then again (only posting changes) on load, once scrolling or resizing
    /// settles (at most once a second while it goes on), back-forward cache restores, `theme-color` edits,
    /// appearance changes and theme toggles on the root elements. A hidden page (another tab, or a page not on
    /// screen) doesn't sample until it shows again. Runs in the client world, so pages can't see or spoof it.
    static func userScript() -> WKUserScript {
        WKUserScript(source: liveScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
    }

    /// Receives the live script's samples for one page.
    final class Messages: NSObject, WKScriptMessageHandler {
        private let onSample: (SiteEdges, URL?) -> Void

        init(onSample: @escaping (SiteEdges, URL?) -> Void) { self.onSample = onSample }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let values = body["c"] as? [NSNumber],
                  let edges = SiteEdges(values.map(\.doubleValue)) else { return }
            onSample(edges, (body["href"] as? String).flatMap(URL.init(string:)))
        }
    }

    private static let liveScript = """
        (() => {
            if (window.__boazSiteEdges) return;
            window.__boazSiteEdges = true;
            \(sampler)
            let last = '', timer = 0, lastRun = 0, missed = false, scrollTimer = 0, settleTimer = 0;
            const post = () => {
                timer = 0;
                if (document.hidden) { missed = true; return; }
                lastRun = Date.now();
                const c = sampleEdges(), key = c.join();
                if (key === last) return;
                last = key;
                window.webkit.messageHandlers.\(messageName).postMessage({ href: location.href, c });
            };
            const schedule = (delay = 0) => {
                if (timer) return;
                if (document.hidden) { missed = true; return; }
                timer = setTimeout(() => requestAnimationFrame(post), delay);
            };
            const moved = () => {
                clearTimeout(scrollTimer);
                if (Date.now() - lastRun > 1000) schedule();
                scrollTimer = setTimeout(() => schedule(), 150);
            };
            addEventListener('scroll', moved, { passive: true, capture: true });
            addEventListener('resize', moved, { passive: true });
            addEventListener('load', () => schedule());
            addEventListener('pageshow', () => { last = ''; schedule(); });
            document.addEventListener('visibilitychange', () => {
                if (!document.hidden && missed) { missed = false; schedule(); }
            });
            matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => schedule(50));
            // Theme-color changes count, and <title> changes, which mark a single-page app's route change. Other tags in
            // <head> churn constantly.
            const isThemeColor = n => n.nodeName === 'META' && /^theme-color$/i.test(n.getAttribute('name') || '');
            const isTitle = n => n.nodeName === 'TITLE';
            new MutationObserver(records => {
                if (records.some(r => r.type === 'attributes' ? isThemeColor(r.target)
                    : isTitle(r.target) || [...r.addedNodes, ...r.removedNodes].some(n => isThemeColor(n) || isTitle(n)))) schedule(100);
            }).observe(document.head || document.documentElement,
                { subtree: true, childList: true, attributes: true, attributeFilter: ['content', 'media', 'name'] });
            // Theme switches flip a class or attribute on <html> or <body>; their transitions finish later. Pages
            // that keep rewriting them (scroll locks, animations) sample once at the start and once they stop.
            const settled = () => {
                if (!settleTimer) schedule(50);
                clearTimeout(settleTimer);
                settleTimer = setTimeout(() => { settleTimer = 0; schedule(); }, 450);
            };
            new MutationObserver(settled).observe(document.documentElement, { attributes: true });
            if (document.body) new MutationObserver(settled).observe(document.body, { attributes: true });
            schedule();
        })();
        """

    /// The Mac's reading: every edge and the left one, or null while the page has no viewport (a background tab is
    /// laid out at 0×0, so only `body` and `html` would be read).
    static let macSample = "return innerWidth && innerHeight ? [...sampleEdges(), ...sampleLeftEdge()] : null;"

    /// Defines `sampleEdges()`, returning the top, bottom and page background `r, g, b` (0–255). Colors
    /// go through a 1px canvas so WebKit's own CSS parser handles every syntax (names, hex, rgb, hsl, color(),
    /// oklch…) and converts it to sRGB. Each point composites the backgrounds stacked under it down to the first
    /// opaque one, skipping narrow elements (buttons, logos); then `body`, `html` and the canvas.
    static let sampler = """
        const edgeContext = Object.assign(document.createElement('canvas'), { width: 1, height: 1 })
            .getContext('2d', { willReadFrequently: true });
        const parsedColors = new Map();
        const paint = css => {
            edgeContext.clearRect(0, 0, 1, 1);
            edgeContext.fillStyle = 'transparent';
            edgeContext.fillStyle = css;
            edgeContext.fillRect(0, 0, 1, 1);
            return Array.from(edgeContext.getImageData(0, 0, 1, 1).data);
        };
        const rgba = css => {
            let c = parsedColors.get(css);
            if (c) return c;
            c = paint(css);
            if (parsedColors.size > 64) parsedColors.clear();
            parsedColors.set(css, c);
            return c;
        };
        const over = (top, under) => {
            const a = top[3] / 255;
            return [0, 1, 2].map(i => Math.round(top[i] * a + under[i] * (1 - a)));
        };
        const canvasColor = () => {
            const dark = matchMedia('(prefers-color-scheme: dark)').matches
                && /dark/.test(getComputedStyle(document.documentElement).colorScheme);
            return dark ? [0, 0, 0] : [255, 255, 255];
        };
        const colorAt = (x, y, minWidth, minHeight = 0) => {
            const stack = document.elementsFromPoint(x, y);
            for (const el of [document.body, document.documentElement]) if (el && !stack.includes(el)) stack.push(el);
            const layers = [];
            // A filter on the root changes every color in the page. The Dark site style inverts over its own `::before`.
            const filter = getComputedStyle(document.documentElement).filter;
            for (const el of stack) {
                if (el !== document.body && el !== document.documentElement) {
                    const r = el.getBoundingClientRect();
                    if (r.width < minWidth || r.height < minHeight) continue;
                }
                const style = getComputedStyle(el);
                if (el === document.documentElement && filter !== 'none') {
                    const sheet = rgba(getComputedStyle(el, '::before').backgroundColor);
                    if (sheet[3] === 255) { layers.push(sheet); break; }
                }
                let c = rgba(style.backgroundColor);
                // A gradient background (often under a translucent header) counts as its first color.
                if (c[3] < 255 && style.backgroundImage.includes('gradient')) {
                    const stop = style.backgroundImage.match(/rgba?\\([^)]*\\)/);
                    if (stop) { const g = rgba(stop[0]); if (g[3] > 0) { if (c[3] > 0) layers.push(c); c = g; } }
                }
                if (c[3] === 0) continue;
                layers.push(c);
                if (c[3] === 255) break;
            }
            const color = layers.reduceRight((under, layer) => over(layer, under), canvasColor());
            if (filter === 'none') return color;
            edgeContext.filter = filter;
            const filtered = paint(`rgb(${color})`).slice(0, 3);
            edgeContext.filter = 'none';
            return filtered;
        };
        const sampleEdges = () => {
            const w = innerWidth, h = innerHeight;
            let top = null;
            const meta = [...document.querySelectorAll('meta[name="theme-color" i]')]
                .find(m => m.content && (!m.media || matchMedia(m.media).matches));
            if (meta) {
                const c = rgba(meta.content);
                // Only a translucent theme-color needs what's under it.
                if (c[3] === 255) top = c.slice(0, 3);
                else if (c[3] > 0) top = over(c, colorAt(w / 2, 1, w * 0.9));
            }
            // The page's background: only page-sized layers (wrappers, `body`, `html`), never the cards and section
            // bars scrolling past.
            return [...(top || colorAt(w / 2, 1, w * 0.9)), ...colorAt(w / 2, h - 2, w * 0.9),
                    ...colorAt(w - 2, h / 2, w * 0.9, h - 1)];
        };
        // The page's background at its left edge, with the same page-sized filter (the Mac's open tab meets it there).
        const sampleLeftEdge = () => colorAt(2, innerHeight / 2, innerWidth * 0.9, innerHeight - 1);
        """
}
