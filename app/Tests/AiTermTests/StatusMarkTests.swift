import AppKit
import SwiftUI
import AiTermUI
import Testing
import AiTermTestSupport
@testable import AiTermCore
@testable import AiTerm

@MainActor
struct StatusMarkTests {
    private static func spinnerRotation(atMediaTime time: CFTimeInterval) -> Double {
        time.truncatingRemainder(dividingBy: StatusMark.spinDuration) / StatusMark.spinDuration * 360
    }

    private let size: CGFloat = 40

    /// A mark drawn offscreen on black, `Space.base` of black around it so a stroke that leaves
    /// its box shows.
    private func drawn(_ status: TaskStatus, on surface: Surface = .sidebar, beckons: Bool = false,
                       still: MotionStill = .snapshot) throws -> NSBitmapImageRep {
        let view = StatusMark(status: status, size: size, beckons: beckons)
            .surface(surface)
            .environment(\.motionStill, still)
            .padding(Space.base)
            .background(Color.black)
        let host = testHost(view, size: CGSize(width: size + 2 * Space.base, height: size + 2 * Space.base))
        host.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// The pixel `radius` points from the mark's centre, `degrees` clockwise from three o'clock.
    private func pixel(_ bitmap: NSBitmapImageRep, radius: CGFloat, degrees: CGFloat) throws -> NSColor {
        let scale = CGFloat(bitmap.pixelsWide) / (size + 2 * Space.base)
        let centre = CGFloat(bitmap.pixelsWide) / 2
        let angle = degrees * .pi / 180
        let x = Int(centre + radius * scale * cos(angle)), y = Int(centre + radius * scale * sin(angle))
        return try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }

    /// Whether `pixel` is `color` as the mark draws it: resolved in the dark appearance the host
    /// draws in, and laid over the black behind it. A translucent ink such as `Palette.spinner`
    /// (`muted`, the system's secondary label) is a grey there, not its opaque white.
    private func matches(_ pixel: NSColor, _ color: Color) throws -> Bool {
        var resolved: NSColor?
        try #require(NSAppearance(named: .darkAqua)).performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        let expected = try #require(resolved), alpha = expected.alphaComponent
        return abs(pixel.redComponent - expected.redComponent * alpha) + abs(pixel.greenComponent - expected.greenComponent * alpha)
            + abs(pixel.blueComponent - expected.blueComponent * alpha) < 0.08
    }

    private func isBlack(_ pixel: NSColor) -> Bool {
        pixel.redComponent + pixel.greenComponent + pixel.blueComponent < 0.03
    }

    /// The middle of the stroke: half a stroke in from the box's edge.
    private var band: CGFloat { size / 2 - size * 0.15 / 2 }

    /// Needs input and done are rings like every other look (proposal 1A, 21 Oct 2026): their
    /// colour on the band all the way round, nothing inside it.
    @Test(arguments: [(TaskStatus.needsInput, Palette.amber), (.done, Palette.done)])
    func isARingNotADisc(status: TaskStatus, color: Color) throws {
        let bitmap = try drawn(status)
        for degrees in stride(from: CGFloat(0), to: 360, by: 45) {
            #expect(try matches(pixel(bitmap, radius: band, degrees: degrees), color), "\(status) at \(degrees)°")
        }
        #expect(isBlack(try pixel(bitmap, radius: 0, degrees: 0)), "\(status) is filled in")
        #expect(isBlack(try pixel(bitmap, radius: size * 0.25, degrees: 90)), "\(status) is filled in")
    }

    /// On the accent — a busy primary button — the done ring is white, as the arc is: the accent on
    /// the accent would vanish. Amber stays amber.
    @Test func onTheAccentDoneIsWhiteAndNeedsInputStaysAmber() throws {
        #expect(try matches(pixel(drawn(.done, on: .accent), radius: band, degrees: 90), Palette.onAccent))
        #expect(try matches(pixel(drawn(.needsInput, on: .accent), radius: band, degrees: 90), Palette.amber))
    }

    /// A selected row is neutral (the layered foundation, 13 Nov 2026), not the accent: every mark
    /// on it keeps its own colour — the working arc its grey, needs-input amber, the done ring the
    /// accent — and none turns white, as it does on the accent.
    @Test(arguments: [(TaskStatus.working, Palette.spinner), (.needsInput, Palette.amber), (.done, Palette.done)])
    func onASelectedRowAMarkKeepsItsColour(status: TaskStatus, ink: Color) throws {
        for surface in [Surface.selected, .selectedOnSheet] {
            let bitmap = try drawn(status, on: surface)
            let ring = try (0..<360).map { try pixel(bitmap, radius: band, degrees: CGFloat($0)) }
            #expect(try ring.contains { try matches($0, ink) }, "\(status) on \(surface) lost its colour")
            #expect(try !ring.contains { try matches($0, Palette.onAccent) }, "\(status) on \(surface) turned white")
        }
    }

    /// A drifted branch is amber on a selected row too: the selection no longer whitens a row's words.
    @Test func onASelectedRowADriftedBranchStaysAmber() throws {
        let label = BranchLabel(name: "feat/wrong-branch", extra: 0, drifted: true, detail: "")
        let host = testHost(BranchLabelView(label: label).surface(.selected).padding(Space.base).background(Color.black),
                            appearance: NSAppearance(named: .darkAqua))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // The warmest pixel of the words: amber's red stands well clear of its blue, where white or
        // grey words would have the two equal.
        var warmest: CGFloat = -1
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                warmest = max(warmest, pixel.redComponent - pixel.blueComponent)
            }
        }
        #expect(warmest > 0.3, "the drifted branch is not amber on a selected row")
    }

    /// The whole track remains visible around the arc, from three o'clock to
    /// about five past four, which showed as a gap once the arc turned away from it.
    @Test func theWorkingTrackIsWhole() throws {
        let bitmap = try drawn(.working)
        for degrees in stride(from: CGFloat(5), to: 300, by: 10) {
            #expect(!isBlack(try pixel(bitmap, radius: band, degrees: degrees)), "no track at \(degrees)°")
        }
    }

    /// Every look stays inside its `size` box (proposal 2A, 21 Oct 2026): the arc used to straddle
    /// the circle and reach half a stroke past the idle ring's edge.
    @Test(arguments: [TaskStatus.idle, .working, .needsInput, .background, .waiting, .done])
    func staysInsideItsBox(status: TaskStatus) throws {
        let bitmap = try drawn(status)
        for degrees in stride(from: CGFloat(0), to: 360, by: 15) {
            #expect(isBlack(try pixel(bitmap, radius: size / 2 + 1.5, degrees: degrees)), "\(status) leaves its box at \(degrees)°")
        }
    }

    /// A background mark is the ring in dashes, in the arc's ink: around it ink and black take turns, and there are
    /// `backgroundDashes` of each. On the accent it is white, as the arc is.
    /// A waiting mark (a driven task waiting on the Operator or a person) is drawn the same way.
    @Test(arguments: [TaskStatus.background, .waiting])
    func aBackgroundOrWaitingMarkIsADashedRing(status: TaskStatus) throws {
        for (surface, ink) in [(Surface.sidebar, Palette.spinner), (.accent, Palette.onAccent)] {
            let bitmap = try drawn(status, on: surface)
            let ring = size / 2 - size * 0.15 / 2
            let pixels = try (0..<360).map { try pixel(bitmap, radius: ring, degrees: CGFloat($0)) }
            let inked = pixels.map { !isBlack($0) }
            let dashes = zip(inked, inked.dropFirst() + [inked[0]]).filter { !$0 && $1 }.count
            #expect(dashes == StatusMark.backgroundDashes, "on \(surface): \(dashes) dashes")
            #expect(try pixels.contains { try matches($0, ink) }, "on \(surface): not in the arc's ink")
        }
    }

    /// A window the mark is really in, so its arc joins a layer tree Core Animation draws.
    private func hostInWindow(_ view: some View) -> (NSWindow, NSHostingView<some View>) {
        let host = NSHostingView(rootView: view.background(Color.black))
        host.appearance = NSAppearance(named: .darkAqua)
        let window = testWindow(contentRect: NSRect(x: 0, y: 0, width: size, height: size), styleMask: [.borderless])
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    @Observable fileprivate final class StatusModel {
        var status = TaskStatus.working
        var surface = Surface.sidebar
    }

    fileprivate struct Mark: View {
        let model: StatusModel
        let size: CGFloat
        var beckons = false
        var body: some View { StatusMark(status: model.status, size: size, beckons: beckons).surface(model.surface) }
    }

    /// The arc view inside a hosted mark, which draws the turn.
    private func arc(in view: NSView) throws -> SpinningArcView {
        func find(_ view: NSView) -> SpinningArcView? {
            if let arc = view as? SpinningArcView { return arc }
            return view.subviews.lazy.compactMap(find).first
        }
        return try #require(find(view), "no spinning arc in the mark")
    }

    /// The angle Core Animation draws the arc at now, in degrees clockwise from three o'clock.
    private func angle(_ host: NSView) throws -> Double {
        let layer = try arc(in: host).arc
        let turned = try #require(layer.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double)
        return -turned * 180 / .pi
    }

    /// How far the arc is from where the shared clock puts it, in degrees.
    private func offsetFromClock(_ host: NSView) throws -> Double {
        circularDistance(try angle(host), Self.spinnerRotation(atMediaTime: CACurrentMediaTime()))
    }

    private func circularDistance(_ a: Double, _ b: Double) -> Double {
        abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// The direction of the bright pixels in a view's drawing, in degrees clockwise from three
    /// o'clock. A drawing shows the layers' model values, not an animation's.
    private func drawnDirection(_ host: NSView) throws -> Double {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let centre = CGFloat(bitmap.pixelsWide - 1) / 2
        var sumX = 0.0, sumY = 0.0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                // The track is a dim grey on black; the arc is `muted`, well above it.
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      pixel.redComponent > 0.35 else { continue }
                let direction = atan2(CGFloat(y) - centre, CGFloat(x) - centre)
                sumX += Double(cos(direction)); sumY += Double(sin(direction))
            }
        }
        return atan2(sumY, sumX) * 180 / .pi
    }

    /// Unturned, the arc lies where SwiftUI's `Circle().trim(from: 0, to: 0.15)` lies, and a turn
    /// of a quarter on the layer moves it a quarter clockwise: the angle the clock gives is the
    /// angle on screen, in the direction the arc always turned.
    @Test func theArcTurnsClockwiseFromWhereTheShapeLies() throws {
        let shape = Circle().trim(from: 0, to: 0.15)
            .stroke(Palette.spinner, style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
            .padding(size * 0.15 / 2)
            .frame(width: size, height: size)
        let (shapeWindow, shapeHost) = hostInWindow(shape)
        defer { shapeWindow.close() }
        let (window, host) = hostInWindow(StatusMark(status: .working, size: size))
        defer { window.close() }
        pump(0.1)
        let layer = try arc(in: host).arc
        let unturned = try drawnDirection(host)
        #expect(circularDistance(unturned, try drawnDirection(shapeHost)) < 2)

        layer.transform = CATransform3DMakeRotation(-.pi / 2, 0, 0, 1)
        #expect(circularDistance(try drawnDirection(host), unturned + 90) < 2)
    }

    /// Every working mark shows the same angle, however far apart they started: the one the
    /// shared clock gives.
    @Test func marksStartedApartTurnInStep() throws {
        let (first, a) = hostInWindow(StatusMark(status: .working, size: size))
        defer { first.close() }
        pump(0.43)
        let (second, b) = hostInWindow(StatusMark(status: .working, size: size))
        defer { second.close() }
        pump(0.27)

        #expect(circularDistance(try angle(a), try angle(b)) < 0.5)
        #expect(try offsetFromClock(a) < 3)
    }

    /// The arc turns on Core Animation's clock, not on an update per frame: over half a second
    /// (some thirty frames) its view is not updated at all, and the arc has still moved.
    @Test func aWorkingMarkTurnsWithoutAnUpdatePerFrame() throws {
        let (window, host) = hostInWindow(StatusMark(status: .working, size: size))
        defer { window.close() }
        pump(0.1)
        let before = StatusMark.arcUpdates
        let first = try angle(host)
        pump(0.37)
        let second = try angle(host)

        #expect(StatusMark.arcUpdates - before == 0, "the arc was updated \(StatusMark.arcUpdates - before) times in 0.37 s")
        #expect(circularDistance(first, second) > 30, "the arc did not turn")
    }

    /// Switching from activity to background work installs the slow dashed animation; selecting
    /// the row and returning to work keep both animations alive.
    @Test func backgroundActivityTurnsThroughStatusAndSelectionChanges() throws {
        let model = StatusModel()
        let (window, host) = hostInWindow(Mark(model: model, size: size))
        defer { window.close() }
        pump(0.1)
        model.status = .background
        model.surface = .selected
        pump(0.1)
        let waiting = try arc(in: host)
        #expect(waiting.style == .dashed && waiting.arc.lineDashPattern?.count == 2)
        #expect(waiting.arc.animation(forKey: SpinningArcView.spinKey)?.duration == StatusMark.backgroundSpinDuration)
        let first = try angle(host)
        pump(0.35)
        #expect(circularDistance(first, try angle(host)) > 10, "the background ring must keep turning on the selected row")
        model.status = .working
        pump(0.1)
        #expect(try arc(in: host).style == .arc)
        let resumed = try angle(host)
        pump(0.25)
        #expect(circularDistance(resumed, try angle(host)) > 30, "resumed work must animate again")
    }

    /// Many working marks cost no more updates than one does: none per frame.
    @Test func manyWorkingMarksUpdateNothingPerFrame() {
        let marks = HStack(spacing: 0) {
            ForEach(0..<20, id: \.self) { _ in StatusMark(status: .working, size: size) }
            ForEach(0..<20, id: \.self) { _ in StatusMark(status: .idle, size: size) }
        }
        let (window, _) = hostInWindow(marks)
        defer { window.close() }
        pump(0.1)
        let before = StatusMark.arcUpdates
        pump(0.55)

        #expect(StatusMark.arcUpdates - before == 0, "twenty arcs were updated \(StatusMark.arcUpdates - before) times in 0.55 s")
    }

    /// The spell after a pause turns too, on the clock. An animation flag that outlived the
    /// working branch once latched on, and every later spell drew a still arc
    /// (docs/status-model.md, "The frozen spinner").
    @Test func aMarkThatWorksAgainTurnsAgain() throws {
        let model = StatusModel()
        let (window, host) = hostInWindow(Mark(model: model, size: size))
        defer { window.close() }
        pump(0.2)
        model.status = .done
        pump(0.2)
        model.status = .working
        pump(0.1)
        let first = try angle(host)
        pump(0.3)

        #expect(circularDistance(first, try angle(host)) > 30, "the second spell's arc did not turn")
        #expect(try offsetFromClock(host) < 3)
    }

    /// A row's hover or selection changes the surface, which re-runs `StatusMark`'s body and
    /// recolours the arc. The arc stays on the clock through every change.
    @Test func aSurfaceChangeLeavesTheArcInPhase() throws {
        let model = StatusModel()
        let (window, host) = hostInWindow(Mark(model: model, size: size))
        defer { window.close() }
        pump(0.35)
        for surface in [Surface.hover, .selected, .accent, .sidebar] {
            model.surface = surface
            pump(0.17)
            #expect(try offsetFromClock(host) < 3, "on \(surface) the arc left the clock")
        }
    }

    /// A list recycles a row's cell: the view leaves its window and comes back. The arc must be
    /// turning again, on the clock.
    @Test func aRecycledMarkTurnsAgainOnTheClock() throws {
        let model = StatusModel()
        let (window, host) = hostInWindow(Mark(model: model, size: size))
        defer { window.close() }
        pump(0.3)
        window.contentView = NSView()
        pump(0.3)
        window.contentView = host
        pump(0.2)
        let first = try angle(host)
        pump(0.3)

        #expect(circularDistance(first, try angle(host)) > 30, "the recycled arc did not turn")
        #expect(try offsetFromClock(host) < 3)
    }

    // MARK: The glow of a ring that waits on you (proposal "A pulse on the rings that wait on you" C, 3 Dec 2026)

    /// The glowing ring inside a hosted mark, if it has one.
    private func glow(in view: NSView) -> GlowingRingView? { view.firstDescendant(GlowingRingView.self) }

    /// How strong the glow is on screen now: its shadow's presented opacity.
    private func glowStrength(_ host: NSView) throws -> Float {
        let ring = try #require(glow(in: host)).ring
        return try #require(ring.presentation()?.shadowOpacity)
    }

    /// How far the glow's strength travels over the next `seconds`, sampled every tenth of a second. A single pair of
    /// samples can land either side of the beat's turn at equal strength; a spread across most of a beat cannot.
    private func glowSpread(_ host: NSView, over seconds: TimeInterval) throws -> Float {
        var samples = [try glowStrength(host)]
        for _ in 0..<Int(seconds * 10) {
            pump(0.1)
            samples.append(try glowStrength(host))
        }
        return (samples.max() ?? 0) - (samples.min() ?? 0)
    }

    /// A needs-input or done ring that beckons glows: its own ink cast as a shadow `glowRadius` wide, swelling from
    /// none to whole and back once per `Motion.beckon`.
    @Test(arguments: [(TaskStatus.needsInput, Palette.amber), (.done, Palette.done)])
    func aBeckoningRingGlowsInItsOwnInk(status: TaskStatus, color: Color) throws {
        let (window, host) = hostInWindow(StatusMark(status: status, size: size, beckons: true))
        defer { window.close() }
        pump(0.1)
        let view = try #require(glow(in: host), "\(status) does not glow")
        let swell = try #require(view.ring.animation(forKey: GlowingRingView.glowKey) as? CABasicAnimation)
        #expect(swell.keyPath == "shadowOpacity" && swell.autoreverses && swell.repeatCount == .infinity)
        #expect(swell.duration * 2 == Motion.beckon)
        #expect(view.ring.shadowRadius == RingGeometry.glowRadius(size))
        #expect(view.ring.shadowOffset == .zero)
        #expect(view.ring.shadowColor == view.ring.strokeColor)
        let stroke = try #require(view.ring.strokeColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
        #expect(try matches(stroke, color))
    }

    /// Every glow keeps media time's beat: two marks started apart glow equally strongly, and the glow's first beat
    /// starts a whole number of periods into media time.
    @Test func glowsStartedApartAreInStep() throws {
        let (first, a) = hostInWindow(StatusMark(status: .done, size: size, beckons: true))
        defer { first.close() }
        pump(0.43)
        let (second, b) = hostInWindow(StatusMark(status: .needsInput, size: size, beckons: true))
        defer { second.close() }
        pump(0.27)

        #expect(abs(try glowStrength(a) - glowStrength(b)) < 0.05)
        let ring = try #require(glow(in: b)).ring
        let begin = ring.convertTime(try #require(ring.animation(forKey: GlowingRingView.glowKey)).beginTime, to: nil)
        let phase = begin.truncatingRemainder(dividingBy: Motion.beckon)
        #expect(min(phase, Motion.beckon - phase) < 0.01, "the glow began \(phase) s off the clock")
    }

    /// The glow is Core Animation's: over most of a beat its view is not updated once, and the glow has changed.
    @Test func aGlowingRingUpdatesNothingPerFrame() throws {
        let (window, host) = hostInWindow(StatusMark(status: .done, size: size, beckons: true))
        defer { window.close() }
        pump(0.1)
        let before = StatusMark.glowUpdates
        let spread = try glowSpread(host, over: 0.8)

        #expect(StatusMark.glowUpdates - before == 0, "the glow was updated \(StatusMark.glowUpdates - before) times in 0.8 s")
        #expect(spread > 0.2, "the glow did not change: \(spread)")
    }

    /// Only needs input and done glow, and only where the caller beckons: working, background, waiting and idle never
    /// do, and a mark that does not beckon (a count chip, a card, a checklist) keeps the plain ring.
    @Test(arguments: TaskStatus.allCases)
    func onlyARingThatWaitsOnYouGlows(status: TaskStatus) throws {
        for beckons in [true, false] {
            let (window, host) = hostInWindow(StatusMark(status: status, size: size, beckons: beckons))
            defer { window.close() }
            pump(0.05)
            #expect((glow(in: host) != nil) == (beckons && status.needsAttention), "\(status), beckons \(beckons)")
        }
    }

    /// A ring that stops waiting on you stops glowing, and one that waits again glows again, on the clock.
    @Test func aRingThatStopsWaitingStopsGlowing() throws {
        let model = StatusModel()
        model.status = .done
        let (window, host) = hostInWindow(Mark(model: model, size: size, beckons: true))
        defer { window.close() }
        pump(0.1)
        #expect(glow(in: host) != nil)
        model.status = .working
        pump(0.1)
        #expect(glow(in: host) == nil, "a working mark still glows")
        model.status = .needsInput
        pump(0.1)
        let spread = try glowSpread(host, over: 0.8)
        #expect(spread > 0.2, "the second glow did not move: \(spread)")
    }

    /// Under Reduce Motion a ring that beckons is the plain ring: no glow view, its ink on the band all the way
    /// round, and nothing outside its box.
    @Test(arguments: [(TaskStatus.needsInput, Palette.amber), (.done, Palette.done)])
    func underReduceMotionABeckoningRingIsPlain(status: TaskStatus, color: Color) throws {
        let (window, host) = hostInWindow(StatusMark(status: status, size: size, beckons: true).environment(\.motionStill, .reduceMotion))
        defer { window.close() }
        pump(0.05)
        #expect(glow(in: host) == nil)
        let bitmap = try drawn(status, beckons: true, still: .reduceMotion)
        for degrees in stride(from: CGFloat(0), to: 360, by: 45) {
            #expect(try matches(pixel(bitmap, radius: band, degrees: degrees), color), "\(status) at \(degrees)°")
            #expect(isBlack(try pixel(bitmap, radius: size / 2 + 1.5, degrees: degrees)), "\(status) glows at \(degrees)°")
        }
    }

    /// A snapshot poses the glow at its peak: the band is still the ring's ink all the way round, the glow tints what
    /// lies just outside the box, and the centre stays darker than the band. (`isARingNotADisc` keeps a plain ring:
    /// at 40 pt the 12 pt glow reaches inside past its quarter-diameter sample.)
    @Test(arguments: [(TaskStatus.needsInput, Palette.amber), (.done, Palette.done)])
    func aBeckoningRingInASnapshotGlowsAroundItsBand(status: TaskStatus, color: Color) throws {
        let bitmap = try drawn(status, beckons: true)
        for degrees in stride(from: CGFloat(0), to: 360, by: 45) {
            #expect(try matches(pixel(bitmap, radius: band, degrees: degrees), color), "\(status) at \(degrees)°")
            let outside = try pixel(bitmap, radius: size / 2 + 1.5, degrees: degrees)
            #expect(!isBlack(outside), "\(status) has no glow at \(degrees)°")
            let warm = outside.redComponent > outside.blueComponent
            #expect(warm == (status == .needsInput), "\(status)'s glow is not in its ink at \(degrees)°")
        }
        let centre = try pixel(bitmap, radius: 0, degrees: 0), ring = try pixel(bitmap, radius: band, degrees: 0)
        #expect(centre.redComponent + centre.greenComponent + centre.blueComponent
                < (ring.redComponent + ring.greenComponent + ring.blueComponent) / 2, "\(status) is filled in")
    }
}
