import AppKit
import SwiftUI

/// The main window layout (handoff §1):
///
///     ┌ Library ┬ Preview column ┬ Transcript ┬ Inspector ┐
///     ├─────────┴────────────────┴────────────┴───────────┤
///     │ Timeline (full width)                              │
///     └────────────────────────────────────────────────────┘
///
/// Built with AppKit's `NSSplitViewController` rather than SwiftUI's split views because it
/// gives us, for free: remembered divider positions (`autosaveName`), proper macOS sidebar
/// and inspector behaviour, and animated collapsing. Each pane is still a SwiftUI view,
/// hosted in an `NSHostingController`.
struct EditorSplitView: NSViewControllerRepresentable {
    let session: EditorSession

    func makeNSViewController(context: Context) -> EditorSplitController {
        EditorSplitController(session: session)
    }

    /// Take whatever size the window offers. Without this, SwiftUI asks the split view for its
    /// "fitting" size, which can be huge, and the window grows to fill the screen.
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: EditorSplitController, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1512, height: 982))
    }

    func updateNSViewController(_ controller: EditorSplitController, context: Context) {
        // Reading these here makes SwiftUI call update again when they change.
        controller.setLibraryCollapsed(!session.libraryVisible)
        controller.setInspectorCollapsed(!session.inspectorVisible)
    }
}

final class EditorSplitController: NSSplitViewController {
    private let session: EditorSession
    private let middle = NSSplitViewController()
    private var libraryItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!

    init(session: EditorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        // Outer split: top (the four columns) over the timeline.
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        splitView.autosaveName = "EditorOuterSplit"

        // Middle split: library | preview | transcript | inspector.
        middle.splitView.isVertical = true
        middle.splitView.dividerStyle = .thin
        middle.splitView.autosaveName = "EditorMiddleSplit"

        libraryItem = NSSplitViewItem(sidebarWithViewController: host(LibrarySidebar(session: session)))
        libraryItem.minimumThickness = 200
        libraryItem.maximumThickness = 360
        libraryItem.canCollapse = true

        let preview = NSSplitViewItem(viewController: host(PreviewColumn(session: session)))
        preview.minimumThickness = 360
        preview.holdingPriority = .init(260)   // extra width goes to the transcript (handoff §1)

        let transcript = NSSplitViewItem(viewController: host(TranscriptPane(session: session)))
        transcript.minimumThickness = 320
        transcript.holdingPriority = .init(250)

        inspectorItem = NSSplitViewItem(inspectorWithViewController: host(InspectorPanel(session: session)))
        inspectorItem.minimumThickness = 260
        inspectorItem.maximumThickness = 420
        inspectorItem.canCollapse = true

        for item in [libraryItem!, preview, transcript, inspectorItem!] { middle.addSplitViewItem(item) }

        let top = NSSplitViewItem(viewController: middle)
        top.minimumThickness = 360
        let timeline = NSSplitViewItem(viewController: host(TimelinePane(session: session)))
        timeline.minimumThickness = 150
        timeline.holdingPriority = .init(260)   // window resizes change the top area first
        addSplitViewItem(top)
        addSplitViewItem(timeline)

        super.viewDidLoad()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyDefaultSizesOnFirstLaunch()
    }

    /// The first time the window opens there are no saved divider positions, so set the
    /// handoff's laptop defaults. After that, `autosaveName` restores Adam's own sizes.
    private func applyDefaultSizesOnFirstLaunch() {
        let key = "EditorDefaultSizesApplied"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let height = splitView.bounds.height
        splitView.setPosition(height - Theme.Laptop.timeline, ofDividerAt: 0)
        let s = middle.splitView
        let lib = Theme.Laptop.library
        s.setPosition(lib, ofDividerAt: 0)
        s.setPosition(lib + Theme.Laptop.previewColumn, ofDividerAt: 1)
        s.setPosition(s.bounds.width - Theme.Laptop.inspector, ofDividerAt: 2)
    }

    func setLibraryCollapsed(_ collapsed: Bool) {
        guard isViewLoaded, libraryItem.isCollapsed != collapsed else { return }
        libraryItem.animator().isCollapsed = collapsed
    }

    func setInspectorCollapsed(_ collapsed: Bool) {
        guard isViewLoaded, inspectorItem.isCollapsed != collapsed else { return }
        inspectorItem.animator().isCollapsed = collapsed
    }

    private func host<V: View>(_ view: V) -> NSViewController {
        let c = NSHostingController(rootView: view)
        // Let the split view decide sizes; don't let SwiftUI's preferred size fight it.
        c.sizingOptions = []
        return c
    }
}
