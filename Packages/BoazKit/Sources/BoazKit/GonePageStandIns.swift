/// One stand-in per closed tab id (#189). A tab's browser can render once more after the tab is gone. The stand-in is
/// built once per id, never by a body pass: a fresh one each time would re-render forever, and a loaded one would
/// reload a closed tab. It leaves with `release`, the last browser showing it.
public struct GonePageStandIns<Page> {
    private var standIns: [String: Page] = [:]

    public init() {}

    /// The stand-in for a gone tab id: the same instance every call. `make` runs only the first time.
    public mutating func standIn(for tabID: String, make: () -> Page) -> Page {
        if let existing = standIns[tabID] { return existing }
        let page = make()
        standIns[tabID] = page
        return page
    }

    public mutating func release(_ tabID: String) { standIns[tabID] = nil }

    public var count: Int { standIns.count }
}
