import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

#if DEBUG
/// A renderer has no live AppController and never enters the product's launch or shutdown paths.
@MainActor
final class SnapshotAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Snapshots.runIfRequested()
        NSApp.terminate(nil)
    }
}

/// Renders the sidebar, every sheet and every Settings tab to PNGs, offscreen, so the
/// implementation can be checked against the design without a screen recorder.
/// Only runs when `AITERM_SNAPSHOT_DIR` is set; `scripts/snapshots.sh` is the front door, and it
/// runs the debug build, so a release build carries none of this.
///
/// Each image is a `Snapshot`: a file name and a view built from a fixture of its own, so no image
/// depends on another having been drawn first. The README's picture is drawn last and apart
/// (`ReadmeDesktop`): it is artwork, not one of the views being checked.
@MainActor
enum Snapshots {
    /// The one instant every image is drawn at, and the calendar it is read in. Fixture times and
    /// the footer's "now" come from here, never the wall clock, so two runs — an hour or a month
    /// apart, on any machine — draw the same labels. Midday UTC on a Wednesday: a reset two hours
    /// on shares the day, one three days on is a Saturday.
    static let clock: FooterClock = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return FooterClock(now: Date(timeIntervalSince1970: 1_773_230_400), calendar: calendar)  // 2026-03-11 12:00 UTC
    }()

    /// Whether the images are drawn by a real window (`AITERM_SNAPSHOT_HOSTED=1`) rather than
    /// `ImageRenderer`, which cannot draw AppKit-backed controls or a `List`.
    static let hosted = ProcessInfo.processInfo.environment["AITERM_SNAPSHOT_HOSTED"] == "1"

    /// The regression set, in the order it is drawn — the order it has always been drawn in: no
    /// image reads another's fixture, but `ImageRenderer`'s antialiasing of one has been seen to
    /// move by a level with what was drawn before it, so an added image is checked against the
    /// images drawn after it.
    static var regressionSet: [Snapshot] {
        SidebarSnapshots.rows + SheetSnapshots.all + SettingsSnapshots.all + [SidebarSnapshots.marks]
            + SidebarSnapshots.states + SidebarSnapshots.drafts + SheetSnapshots.initialization
            + SidebarSnapshots.backgroundWorkCards + SignalSnapshots.all + SignalSidebarSnapshots.all + SignalSettingsSnapshots.all
            + OperatorDecisionSnapshots.all + SheetSnapshots.listWidths + SettingsSnapshots.projectWidths + SignalSnapshots.widths
            + SignalSnapshots.scheduled + DrawnForms.all + SignalSnapshots.project + SheetSnapshots.projectSignalsSheets + SignalSidebarSnapshots.errors + SignalSidebarSnapshots.cards + SignalSidebarSnapshots.line
    }

    static func runIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["AITERM_SNAPSHOT_DIR"] else { return false }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // `AITERM_SNAPSHOT_ONLY` names the one image to draw: `scripts/readme-picture.sh` draws
        // just the README's.
        let only = ProcessInfo.processInfo.environment["AITERM_SNAPSHOT_ONLY"]
        for snapshot in regressionSet + [ReadmeDesktop.snapshot]
        where (hosted || !snapshot.hostedOnly) && (only == nil || only == snapshot.file) {
            write(snapshot.view(), to: out.appendingPathComponent(snapshot.file))
        }

        print("snapshots written to \(out.path)")
        return true
    }

    private static func write(_ view: some View, to url: URL) {
        if hosted {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark).environment(\.footerClock, clock)
                .environment(\.motionStill, .snapshot))
            let size = host.fittingSize
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            // View captures need layout, not a visible window. Keep fixture rendering from
            // covering live work; an explicit WindowServer capture retains its native path.
            if ProcessInfo.processInfo.environment["AITERM_SNAPSHOT_NATIVE_CAPTURE"] != "1" {
                window.alphaValue = 0
                window.ignoresMouseEvents = true
            }
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            if ProcessInfo.processInfo.environment["AITERM_SNAPSHOT_NATIVE_CAPTURE"] == "1" {
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
                try? capture.run()
                capture.waitUntilExit()
                if capture.terminationStatus == 0 { window.orderOut(nil); return }
                // Never a view capture in its place: a comparison would then pass on another renderer's picture.
                print("error: no WindowServer capture of \(url.lastPathComponent); give the terminal Screen Recording in System Settings")
                exit(1)
            }
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) { try? png.write(to: url) }
            }
            window.orderOut(nil)
            return
        }
        guard let png = png(view) else { print("could not render \(url.lastPathComponent)"); return }
        try? png.write(to: url)
    }

    /// The PNG `snapshot` draws offscreen — `ImageRenderer`, ×2, dark, the fixed clock, still spinners —
    /// as the fixture render smoke checks use it. Hosted captures use the window path above.
    static func png(of snapshot: Snapshot) -> Data? { png(snapshot.view()) }

    private static func png(_ view: some View) -> Data? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).environment(\.snapshotRendering, true)
            .environment(\.footerClock, clock).environment(\.motionStill, .snapshot))
        renderer.scale = 2
        // `colorScheme` reaches SwiftUI; an AppKit colour resolves against the drawing appearance,
        // which is the app's only while `Appearance.apply` has run. Pinned here, the images are
        // dark whatever the process or the system is set to.
        var png: Data?
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) else { return }
            png = rep.representation(using: .png, properties: [:])
        }
        return png
    }
}

/// One image: the file it is written to and the view it draws, built when it is drawn and from
/// nothing another image touched.
struct Snapshot {
    let file: String
    /// Drawn only by the hosted renderer: `ImageRenderer` never materialises a `List`.
    let hostedOnly: Bool
    let view: @MainActor () -> AnyView

    init<Content: View>(_ file: String, hostedOnly: Bool = false, view: @escaping @MainActor () -> Content) {
        self.file = file
        self.hostedOnly = hostedOnly
        self.view = { AnyView(view()) }
    }
}

/// Set while `ImageRenderer` draws, which cannot materialise a `ScrollView`'s contents:
/// `SheetLayout` then lays its content out flat and clipped instead.
private struct SnapshotRenderingKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var snapshotRendering: Bool {
        get { self[SnapshotRenderingKey.self] }
        set { self[SnapshotRenderingKey.self] = newValue }
    }
}
#endif
