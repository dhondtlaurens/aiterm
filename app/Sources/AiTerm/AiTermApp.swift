import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

@main
@MainActor
final class AiTermApp: NSObject, NSApplicationDelegate {
    static func main() {
        if WorkerGuardEntry.runIfRequested() { return }
        // What `scripts/release.sh` asks a built bundle: the workspace format it saves.
        if CommandLine.arguments.dropFirst().first == "--workspace-format" { print(UpdateScripts.current); return }
        Appearance.drawTextUnthickened()
        let app = NSApplication.shared
        Appearance.apply()
        #if DEBUG
        // Select fixture rendering before live preferences, Keychain reads or services.
        if ProcessInfo.processInfo.environment["AITERM_SNAPSHOT_DIR"] != nil {
            let delegate = SnapshotAppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
            return
        }
        #endif
        let delegate = AiTermApp(); app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    /// Built on first use, which at launch is after the update scripts ran: a script may change
    /// preferences the controller reads when it is made.
    var controller: AppController {
        if let built { return built }
        let made = makeController()
        built = made
        return made
    }
    private var built: AppController?
    private let makeController: () -> AppController
    private let workspaceURL: URL
    private let updateDefaults: UserDefaults
    /// The controller's prompter once it exists; until then, alerts of the launch's own.
    private var launchPrompter: any Prompter { built?.prompter ?? ModalPrompter() }
    private(set) lazy var updates = UpdateController.live(prompter: launchPrompter)

    override convenience init() {
        self.init(makeController: { .live() }, workspaceURL: StateStore.defaultURL, updateDefaults: .standard)
    }
    convenience init(controller: AppController) {
        self.init(makeController: { controller }, workspaceURL: controller.workspace.file.url, updateDefaults: ScratchDefaults.make())
        built = controller
    }
    private init(makeController: @escaping () -> AppController, workspaceURL: URL, updateDefaults: UserDefaults) {
        self.makeController = makeController
        self.workspaceURL = workspaceURL
        self.updateDefaults = updateDefaults
        super.init()
    }
    var window: NSWindow!
    /// Where the drafts stand, beside the sidebar: made with the sidebar, its window on first use.
    private(set) var pane: PaneWindow?
    /// Backpack Mode, its window made as it opens.
    private(set) var backpack: BackpackWindow?
    private lazy var archiveShortcut = ArchiveShortcut { [weak self] in self?.showArchive() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DevBuildIcon.apply()
        updates.finishPreviousUpdate()
        guard prepareWorkspace() else { NSApp.terminate(nil); return }
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let saved = controller.state.sidebarFrame
        let scale = controller.preferences.interfaceSize.scale
        let minimum = scale(Size.sidebarMinWidth)
        var initialFrame = saved ?? CGRect(x: screen.minX + 12, y: screen.minY, width: scale(Size.sidebarWidth), height: screen.height)
        // Never narrower than the sidebar's content, which a larger interface size since the save
        // widens. Keeping the origin fixed avoids making the window jump sideways on launch.
        initialFrame.size.width = max(initialFrame.width, minimum)
        window = NSWindow(contentRect: initialFrame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "AiTerm"; window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        // The sidebar's ground behind the SwiftUI content too, so a live resize never shows AppKit's.
        window.backgroundColor = NSColor(Palette.sidebar)
        window.minSize = NSSize(width: minimum, height: 400)
        window.contentView = NSHostingView(rootView: SidebarView(controller: controller))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        let tiling = controller.tiling
        tiling.sidebarWindow = window
        let pane = PaneWindow(controller: controller)
        self.pane = pane
        backpack = BackpackWindow(controller: controller)
        controller.focus.pane = pane
        controller.focus.itermIsFrontmost = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ItermPreferences.bundleIdentifier }
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak tiling] _ in MainActor.assumeIsolated { tiling?.sidebarMoved() } }
        NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak tiling] _ in MainActor.assumeIsolated { tiling?.sidebarMoved() } }
        NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main) { [weak tiling, weak pane] _ in
            MainActor.assumeIsolated { tiling?.sheetWillBegin(); pane?.sheetWillBegin() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main) { [weak tiling, weak pane] _ in
            MainActor.assumeIsolated { tiling?.sheetDidEnd(); pane?.sheetDidEnd() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak tiling] _ in MainActor.assumeIsolated { tiling?.sidebarMoved() } }
        // Closing the sidebar quits, as it always has: the drafts' pane window would otherwise keep the app open
        // with no sidebar to reach anything from.
        // Asked once the close is done, as AppKit asks after the last window: a quit cancelled then brings the sidebar
        // back (`applicationShouldTerminate`), where during the close it would be closed again under it.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        buildMenu()
        archiveShortcut.start()
        controller.start()
    }

    /// The sidebar's own close quits (`willCloseNotification`), whatever other window is up: asked here too, it would
    /// ask a cancelled quit's question twice.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = built, controller.workspaceLoaded else { return .terminateNow }
        controller.tiling.finishPendingMove()
        // Changes wait a moment to be saved together; whatever is still waiting is saved now.
        if controller.workspace.flush() { return .terminateNow }
        let answer = controller.prompter.askBlocking(AlertPrompt(
            message: "Workspace changes haven’t been saved",
            detail: "Quit without saving to discard changes since the last save, or cancel to keep working.",
            buttons: ["Cancel Quit", "Quit Without Saving"], escape: 0))
        if answer.button == 1 { return .terminateNow }
        window?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        archiveShortcut.stop()
        // Quitting saves nothing of an open Settings, shown or not: the size picked in it goes back, as Cancel puts it.
        // That can change the sidebar's own frame, after the quit's last save.
        if let settings = built?.panes.settings {
            settings.stop()
            built?.workspace.flush()
        }
        built?.shutdown()
    }

    func prepareWorkspace() -> Bool {
        while true {
            do {
                guard try updateWorkspace() else { return false }
                try controller.workspace.load()
                return true
            } catch {
                let answer = controller.prompter.askBlocking(AlertPrompt(
                    message: "AiTerm couldn’t open your workspace",
                    detail: error.localizedDescription
                        + "\n\nRestoring a backup may omit recent changes. The original file will be preserved.",
                    buttons: ["Retry", "Restore Backup", "Reveal in Finder", "Quit"],
                    unavailable: controller.workspace.file.hasValidBackup ? [] : ["Restore Backup"], escape: 3))
                switch answer.button {
                case 0: continue
                case 1:
                    // Read on the next pass, once the update scripts brought a backup from before an update forward.
                    do { try controller.workspace.file.replaceWithBackup() }
                    catch { controller.prompter.askBlocking(AlertPrompt(message: error.localizedDescription)) }
                case 2:
                    NSWorkspace.shared.activateFileViewerSelecting([controller.workspace.file.url.deletingLastPathComponent()])
                default: return false
                }
            }
        }
    }

    /// Brings the workspace file into this build's format, under the progress panel: false when
    /// AiTerm should quit instead, because the file is newer than this build, the person declined, or
    /// a script failed. A file that cannot be read throws, for the alert that offers its backup.
    func updateWorkspace() throws -> Bool {
        let updater = WorkspaceUpdater(url: workspaceURL)
        let folder = workspaceURL.deletingLastPathComponent()
        switch try updater.plan() {
        case .upToDate:
            return true
        case .newer(let version):
            let answer = launchPrompter.askBlocking(AlertPrompt(
                message: "This workspace was saved by a newer AiTerm",
                detail: "It is in AiTerm \(version)'s format; this AiTerm reads \(updater.current)'s. Install AiTerm \(version) or newer to open it.",
                buttons: ["Quit", "Reveal in Finder"], escape: 0))
            if answer.button == 1 { NSWorkspace.shared.activateFileViewerSelecting([workspaceURL]) }
            return false
        case .update(let from, _):
            let copy = updater.beforeUpdateURL(from: from).lastPathComponent
            if BuildChannel(infoDictionary: Bundle.main.infoDictionary) == .dev {
                let answer = launchPrompter.askBlocking(AlertPrompt(
                    message: "Update the workspace for AiTerm \(updater.current)?",
                    detail: "This development build shares the workspace with the installed AiTerm. Once it is updated, "
                        + "an AiTerm that reads \(from)'s format can't open it. The workspace as it is now is kept as \(copy).",
                    buttons: ["Update", "Quit"], escape: 1))
                guard answer.button == 0 else { return false }
            }
            // UserDefaults is documented as thread-safe; the SDK just does not mark it `Sendable`.
            nonisolated(unsafe) let defaults = updateDefaults
            let home = FileManager.default.homeDirectoryForCurrentUser
            do {
                try UpdateProgressPanel.showWhile("Updating your workspace for AiTerm \(updater.current)…") {
                    try updater.run(defaults: defaults, home: home)
                }
                return true
            } catch {
                let answer = launchPrompter.askBlocking(AlertPrompt(
                    message: "AiTerm couldn’t update your workspace",
                    detail: error.localizedDescription + "\n\nThe workspace as it was before the update is kept as \(copy).",
                    buttons: ["Quit", "Reveal in Finder"], escape: 0))
                if answer.button == 1 { NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(copy)]) }
                return false
            }
        }
    }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        // The HIG's order: About and Check for Updates…, Settings…, the Hide items, Quit — each
        // group apart. Hide, Hide Others and Show All are NSApplication's own actions.
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About AiTerm", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide AiTerm", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit AiTerm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        // What the "+" menus create, in their order: PROJECTS, a project, then OPERATOR. The first three New
        // items act on the target project — the selected header's, or the selected row's. Each key
        // is plain ⌘ and the item's initial. No Window menu: the sidebar and the drafts' pane are the
        // app's windows, and a Close item's ⌘W on the sidebar would quit without a word (docs/keyboard.md).
        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Add Project…", action: #selector(addProject), keyEquivalent: "p")
        fileMenu.addItem(withTitle: "Add Divider…", action: #selector(addDivider), keyEquivalent: "d")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "New Task…", action: #selector(newTask), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "New Review…", action: #selector(newReview), keyEquivalent: "r")
        fileMenu.addItem(withTitle: "New Terminal…", action: #selector(newTerminal), keyEquivalent: "t")
        fileMenu.addItem(withTitle: "New Signal…", action: #selector(newSignal), keyEquivalent: "s")
        fileMenu.addItem(.separator())
        // Only while a draft's form has the keyboard: the pane window has no close button, and the sidebar none
        // that ⌘W should reach.
        fileMenu.addItem(withTitle: "Discard Draft", action: #selector(discardDraft), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        // The standard Edit menu: without it the app has no Cut/Copy/Paste/Undo key equivalents,
        // so the text fields in the forms could not be edited normally.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        // Safari's names and keys. Only the sidebar zooms: sheets keep Apple's sizes.
        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Zoom In", action: #selector(zoomIn), keyEquivalent: "+")
        // ⌘= is the unshifted key ⌘+ sits on; Safari answers to both.
        let zoomInAlias = NSMenuItem(title: "Zoom In", action: #selector(zoomIn), keyEquivalent: "=")
        zoomInAlias.isHidden = true
        zoomInAlias.allowsKeyEquivalentWhenHidden = true
        viewMenu.addItem(zoomInAlias)
        viewMenu.addItem(withTitle: "Zoom Out", action: #selector(zoomOut), keyEquivalent: "-")
        viewMenu.addItem(withTitle: "Actual Size", action: #selector(actualSize), keyEquivalent: "0")
        viewMenu.addItem(.separator())
        // ⌘F, though macOS reads it as Find: the sidebar has nothing to find, and a sheet's search
        // fields are covered by the item turning off while one is up.
        viewMenu.addItem(withTitle: "Focus View", action: #selector(showFocusView), keyEquivalent: "f")
        viewMenu.addItem(withTitle: "List View", action: #selector(showListView), keyEquivalent: "l")
        viewMenu.addItem(.separator())
        // The local monitor gives this key to Select All while text is being edited.
        let archiveItem = viewMenu.addItem(withTitle: "Show Archive", action: #selector(archiveFromMenu(_:)), keyEquivalent: "a")
        archiveItem.target = self
        let reviewDecisionsItem = viewMenu.addItem(withTitle: "Review Decisions…", action: #selector(reviewOperatorDecisions), keyEquivalent: "d")
        reviewDecisionsItem.keyEquivalentModifierMask = [.command, .shift]
        // The same action as AiTerm › Settings…, which comes first and so owns ⌘, ; this one shares its key
        // only to show it, and is enabled by the same rule (`validateMenuItem` keys on the action).
        viewMenu.addItem(withTitle: "Show Settings", action: #selector(openSettings), keyEquivalent: ",")
        viewMenu.addItem(.separator())
        // A mode, not a view: apart from them. ⌘B — the free key with the name's initial.
        viewMenu.addItem(withTitle: "Backpack Mode", action: #selector(toggleBackpack), keyEquivalent: "b")
        // AppKit appends Enter Full Screen to a menu titled View; this keeps it apart from the views.
        viewMenu.addItem(.separator())
        viewItem.submenu = viewMenu
        // A Help menu lets macOS inject its native menu-search bar, making menu items like
        // View › Review Decisions… discoverable via Help › Search.
        let helpItem = NSMenuItem(); main.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        helpItem.submenu = helpMenu
        NSApp.mainMenu = main
        NSApp.helpMenu = helpMenu
    }

    @objc func openSettings() { controller.presentSettings() }
    @objc func newTask() { if let project = controller.targetProject { controller.panes.newTask(project: project) } }
    @objc func newReview() { if let project = controller.targetProject { controller.panes.newReview(project: project) } }
    @objc func newTerminal() { if let project = controller.targetProject { controller.sheets.presentNewTerminal(project: project) } }
    @objc func newSignal() { controller.presentNewSignalInOpenSection() }
    /// The form in a window of its own that has the keyboard, if one has.
    private var formWindow: FormWindow? { backpack.flatMap { $0.form.isKey ? $0.form : nil } }
    /// File › Discard Draft (⌘W), called Close on a list and on a form's own window.
    @objc func discardDraft() {
        if let formWindow { return formWindow.close() }
        guard let pane, pane.isKey else { return }
        pane.closeFront()
    }
    @objc func addProject() { Task { await controller.projects.addProject() } }
    /// File › Add Divider… (⌘D): always between projects, whichever section is open.
    @objc func addDivider() { controller.sheets.presentNewDivider() }
    @objc func zoomIn() { changeInterfaceSize(to: controller.preferences.interfaceSize.bigger) }
    @objc func zoomOut() { changeInterfaceSize(to: controller.preferences.interfaceSize.smaller) }
    @objc func actualSize() { changeInterfaceSize(to: .standard) }
    @objc func showFocusView() { controller.showFocusView() }
    @objc func showListView() { controller.showListView() }
    func showArchive() { controller.presentArchive() }
    // AppKit keeps a shared key equivalent only when both items use the same selector. Edit’s
    // item still targets the text responder; this item targets us, and the local monitor routes keys.
    @objc(selectAll:) func archiveFromMenu(_ sender: Any?) { showArchive() }
    @objc func reviewOperatorDecisions() { controller.reviewOperatorDecisions() }
    @objc func toggleBackpack() { controller.toggleBackpack() }

    private func changeInterfaceSize(to size: InterfaceSize?) {
        if let size { controller.tiling.setInterfaceSize(size) }
    }
    @objc func checkForUpdates() { Task { await updates.checkForUpdates() } }
}

extension AiTermApp: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // A sheet does not scale, and Settings with something unsaved puts the size back on Cancel: a zoom made meanwhile
        // would be undone.
        let zoomable = controller.sheet == nil && controller.panes.settings?.differs != true
        switch item.action {
        case #selector(checkForUpdates): return !updates.isBusy
        case #selector(openSettings): return controller.canPresentSettings
        case #selector(newTask), #selector(newReview): return controller.canCreateTask
        case #selector(newTerminal): return controller.canCreateTerminal
        case #selector(newSignal): return controller.canPresentNewSignal
        case #selector(addProject), #selector(addDivider): return controller.canUseFileMenu
        case #selector(discardDraft):
            // Backpack Mode, the Archive, the signals lists and Settings close; a draft, and what Settings has unsaved, is discarded.
            if formWindow != nil { item.title = "Close"; return true }
            let front = pane?.isKey == true ? pane?.front.flatMap(controller.panes.content) : nil
            if case .list(let list)? = front {
                if case .settings(let settings) = list, settings.differs { item.title = "Discard Draft" } else { item.title = "Close" }
            } else { item.title = "Discard Draft" }
            return switch front { case .draft(let draft): !draft.model.creating; case .list: true; case nil: false }
        case #selector(zoomIn): return zoomable && controller.preferences.interfaceSize.bigger != nil
        case #selector(zoomOut): return zoomable && controller.preferences.interfaceSize.smaller != nil
        case #selector(actualSize): return zoomable && controller.preferences.interfaceSize != .standard
        case #selector(showFocusView): return controller.canShowFocusView
        case #selector(showListView): return controller.canShowListView
        case #selector(archiveFromMenu(_:)): return controller.canPresentArchive
        case #selector(reviewOperatorDecisions): return controller.canReviewOperatorDecisions
        case #selector(toggleBackpack):
            item.state = controller.backpack.isOn ? .on : .off
            return true
        default: return true
        }
    }
}
