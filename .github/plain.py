import sys
T='Apps/macOS/Views/SidebarTable.swift'
s=open(T).read()
a=s.index('private final class LineCell: NSHostingView'); b=s.index('/// A line in its table cell, with what')
wrapped='''/// A row's cell: a named element for VoiceOver's rotors to land on, around the row itself.
private final class LineCell: NSView {
    // Left as it is: SwiftUI keeps its elements' frames through this view's own accessibility, so none of it is overridden.
    private let content: NSHostingView<SidebarLineView>
    var line: SidebarLine { content.rootView.line }
    var looks: SidebarTable.Looks? { content.rootView.looks }
    var press: (() -> Void)?

    init(rootView: SidebarLineView) {
        content = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        // The table sizes it, wherever the window's title bar is.
        content.sizingOptions = []
        content.safeAreaRegions = []
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        content.frame = bounds
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { line.name ?? looks?.space.title }
    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }

    func show(_ line: SidebarLineView) { content.rootView = line }
}

'''
plain='''private final class LineCell: NSHostingView<SidebarLineView> {
    var line: SidebarLine { rootView.line }
    var looks: SidebarTable.Looks? { rootView.looks }
    var press: (() -> Void)?

    required init(rootView: SidebarLineView) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ content: SidebarLineView) { rootView = content }
}

'''
open(T,'w').write(s[:a]+(plain if 'plain' in sys.argv else wrapped)+s[b:])
