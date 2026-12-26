import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// In the same room as the README still, macOS chrome and iTerm's Minimal
/// profile surround the real AiTerm rows. Both windows use native points.
@MainActor
enum Desk {
    static let sidebar = box(0, 0, Size.sidebarWidth, 788)
    static let terminal = box(sidebar.maxX + ReadmeDesktop.gap, 0, 932, sidebar.height)
    static let sideShadow = 30.0
    static let terminalShadow = 35.0
    static let choice = Camera(647, 665, 474, yaw: -1)
    static let wide = Camera(terminal.maxX / 2, sidebar.midY, 1520)
    static let menuLens = Camera(289, 113, 614, pitch: 4, yaw: 5, roll: -0.75)
    static let add = point(sidebar.maxX - Space.inset - Space.base - Size.statusMark / 2,
                           ReadmeDesktop.titleBar + Space.base + RowDistance.within.above(.standard)
                           - SidebarRowLayout.listGap / 2 + Size.menuRow / 2)
    static let newSignal = point(add.x + 102, add.y + Space.block + Space.tight + Size.menuRow / 2)

    static func establishing(_ t: Double) -> Camera {
        Camera(711, 131, 644, pitch: -6, yaw: -8, roll: 1.65)
            .to(wide, ease(t, 14.36, 15.97), tracking: ANSI.origin(row: 2, prefix: String(Orbit.prompt.prefix(Orbit.prompt.count / 2))))
            .to(Camera(659, 367, 1410, yaw: 2), ease(t, 24.7, 25.75))
    }

    static func open(_ t: Double) -> Double { ease(t, Edit.create + 0.06, 14.36) }
    static func offset(_ t: Double) -> Double { 230 * (1 - open(t)) }

    static var controls: some View {
        HStack(spacing: 8) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { rgb in
                Circle().fill(Color(hex: rgb)).frame(width: 12, height: 12)
            }
        }
        .padding(.leading, 12).frame(height: ReadmeDesktop.titleBar)
    }
}

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

extension Stage {
    func scene() {
        backdrop()
        if time >= Edit.browse && time < Edit.watch { visit(); return }
        if time > Edit.create + 0.06 && time < Edit.signal + 0.52 { workspace() }
        if time >= Edit.signal && time < Edit.save { review() }
        if time >= Edit.save {
            if time < Edit.logo { operate() }
            if time > Edit.logo - Self.foldLead { finale() }
        }
        if time < 14.35 { creation() }
    }

    func workspace() {
        let t = time
        let arrival = Desk.open(t)
        let pan = ease(t, Edit.watch, 26.52)
        let returnToRow = ease(t, Edit.close - 0.05, Edit.focus - 0.015)
        let answer = ease(t, Edit.focus - 0.115, 36.29)

        let desk = Desk.establishing(t)
        // Give the two windows a common horizon as the card folds away.
        let card = desk.to(cardFraming(), pan)
            .to(Camera(221, 247, 632, pitch: -1, yaw: 3), returnToRow)
        let wide = Camera(567, 397, 2440, pitch: -5, yaw: 18, roll: -1.5)
        let lens = card.to(wide, answer).to(wide.to(Desk.choice, answer), answer)
            .to(Camera(631, 682, 362, pitch: 2, yaw: -3, roll: -2), ease(t, 38.56, 39.64))
            .to(Camera(Moon.origin.x, Moon.origin.y, 864), ease(t, 39.55, 41.65))
            .to(Desk.wide, ease(t, Moon.returnStart, Moon.returnEnd))
            .to(Desk.menuLens, ease(t, 44.43, 45.4))

        let focus = ease(t, 25.5, 26.36) - ease(t, 34.81, Edit.focus - 0.03)
        let departure = ease(t, Edit.signal + 0.056, Edit.signal + 0.51)
        let visibility = ease(t, Edit.create + 0.06, 14.17)
        var side = lens
        side.centre.x -= (1 - arrival) * 288 + 1544 * departure + 124 * answer * answer * (1 - ease(t, 37.99, 39.32))
        var right = lens
        right.centre.x += 354 * focus + Desk.offset(t) + 604 * ease(t, Edit.signal + 0.045, Edit.signal + 0.32)
        if t < 15.85 {
            side.centre.x -= 126 * (1 - ease(t, 14.56, 15.32))
            let iris = 69 * during(t, Edit.create + 0.06, 15.85, 0.62)
            let rack = 1 - ease(t, 14.005, 14.315)
            side = side.focused(on: point(282, 218), iris: iris, shift: -378)
            right = right.focused(on: ANSI.origin(row: 2, prefix: "❯ Draw the Moon"), iris: 64 * rack, shift: -522 * rack)
        }
        if t > Edit.close && t < 36.2 {
            let iris = 88 * during(t, Edit.close, 36.2, 0.37)
            let subject = mix(point(292, 218), ANSI.origin(row: 28, prefix: "Which phase"), answer)
            side = side.focused(on: subject, iris: iris, shift: 245 * answer)
            right = right.focused(on: subject, iris: iris, shift: -322 * (1 - ease(answer, 0.06, 0.56)))
        }
        terminal(on: right, alpha: visibility * (1 - focus))
        sidebar(.at(t), on: side, alpha: visibility)
        if t > 38.55 && t < Edit.signal { moon(on: right) }
        if t > 44 && t < Edit.signal + 0.12 { signalMenu(on: side) }
    }
}
