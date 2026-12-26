import SwiftUI
import AiTermUI
@testable import AiTerm

/// iTerm2 and the CLI outside the sidebar follow ReadmeDesktop's dark-ANSI
/// transcript, with the terminal type one size up for the moving camera.
enum ANSI: String {
    case white, dim, green, yellow, pink, lilac, blue, bold, file

    var ink: Color {
        switch self {
        case .white, .file: Color(hex: 0xFDFFF1)
        case .dim: Color(hex: 0x8E8E87)
        case .green: Color(hex: 0xA6E22E)
        case .yellow: Color(hex: 0xE6DB74)
        case .pink: Color(hex: 0xF92672)
        case .lilac: Color(hex: 0xAE81FF)
        case .blue, .bold: Color(hex: 0x66D9EF)
        }
    }

    static let message = Color(hex: 0x6E7066)
    static let step = Space.section
    static let size = InterfaceScale.large(Typography.promptMono.size)

    @MainActor static let type = NSFont(name: "MesloLGS NF", size: size)
        ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    @MainActor static let font = Font(type)
    @MainActor static let cell = (" " as NSString).size(withAttributes: [.font: type]).width
    static let macro = 12.0

    @MainActor static func origin(row: Int, prefix: String) -> CGPoint {
        let w = (prefix as NSString).size(withAttributes: [.font: type]).width
        return point(Desk.terminal.minX + Space.gap + Space.tight + w,
                     ReadmeDesktop.titleBar + Space.block + (Double(row) + 0.5) * step)
    }
}

private struct Line {
    typealias Run = (String, ANSI)
    let row: Int, at: Double
    let words: [Run]
    let message: Bool

    init(_ row: Int, at: Double = 0, message: Bool = false, _ words: Run...) {
        self.row = row
        self.at = at
        self.words = words
        self.message = message
    }

    static func command(_ row: Int, _ t: Double, _ action: String, _ path: String) -> Self {
        Self(row, at: t, ("⏺ ", .green), (action, .bold), ("(", .white), (path, .file), (")", .white))
    }

    var key: String { "line-" + words.map { $0.1.rawValue + $0.0 }.joined(separator: "|") }

    @MainActor var rendered: some View {
        var text = AttributedString()
        for (string, ink) in words {
            var run = AttributedString(string)
            run.foregroundColor = ink.ink
            if ink == .bold { run.font = ANSI.font.bold() }
            if ink == .file { run.underlineStyle = Text.LineStyle(pattern: .dash) }
            text += run
        }
        return Text(text).font(ANSI.font).fixedSize()
            .padding(.horizontal, Space.tight).frame(height: ANSI.step)
    }
}

@MainActor
private enum Claude {
    static let transcript: [Line] = [
        Line(0, ("Claude Code ", .pink), ("· Opus", .white), ("  " + Orbit.moon.worktreePath.abbreviatedHome, .dim)),
        Line(2, at: 14.185, message: true, ("❯ " + Orbit.prompt, .white)),
        Line(4, at: 14.353, ("⏺ ", .green), ("I’ll add a phase picker to the Moon renderer.", .white)),
        .command(6, 14.56, "Read", "Sources/Orbit/Moon.swift"),
        Line(7, at: 14.66, ("  ⎿  Read ", .dim), ("83", .bold), (" lines", .dim)),
        .command(9, 14.94, "Write", "Sources/Orbit/Phase.swift"),
        Line(10, at: 15.18, ("  ⎿  Wrote ", .dim), ("32", .bold), (" lines to ", .dim), ("Sources/Orbit/Phase.swift", .file)),
        .command(12, 15.45, "Update", "Sources/Orbit/Moon.swift"),
        Line(13, at: 15.51, ("  ⎿  Added ", .dim), ("4 lines", .green), (", removed ", .dim), ("1 line", .pink)),
        Line(14, at: 15.60, ("    41    ", .dim), ("func ", .lilac), ("shade", .yellow),
             ("(x: ", .white), ("Double", .blue), (", y: ", .white), ("Double", .blue),
             (", phase: ", .white), ("Phase", .blue), (") -> ", .white), ("Double", .blue), (" {", .white)),
        Line(15, at: 15.66, ("    42 −  ", .pink), ("    return 1", .dim)),
        Line(16, at: 15.73, ("    42 +  ", .green), ("    let ", .lilac), ("z = sqrt(max(0, 1 - x * x - y * y))", .white)),
        Line(17, at: 15.81, ("    43 +  ", .green), ("    let ", .lilac), ("angle = phase.angle", .white)),
        Line(18, at: 15.89, ("    44 +  ", .green), ("    let ", .lilac), ("light = x * sin(angle) - z * cos(angle)", .white)),
        Line(19, at: 15.98, ("    45 +  ", .green), ("    return ", .lilac), ("max(0, light)", .white)),
        Line(20, at: 16.03, ("    46   ", .dim), (" }", .white)),
        .command(22, 16.35, "Bash", "swift test"),
        Line(23, at: 16.45, ("  ⎿  Running in the background", .dim)),
        Line(25, at: 16.76, ("⏺ ", .green), ("Agent", .bold), ("(Check the shadow at quarter moon)", .white)),
        Line(26, at: 16.91, ("  ⎿  Launched in the background", .dim))
    ]
}

extension Stage {
    private func ink(_ line: Line, scale: Double) -> Plate {
        cached("\(line.key)-\(scale)", scale: scale) { Artwork.render(line.rendered, scale: scale) }
    }

    func response(_ text: String, scale: Double) -> Plate {
        ink(Line(0, (text, .white)), scale: scale)
    }

    /// Move the selection through the terminal cells. When Return
    /// lands, retain the chosen words and carry them up to the confirmation.
    private func phaseMenu(on camera: Camera, alpha: Double) {
        let t = time
        let travel = Edit.down.reduce(0.0) { $0 + ease(t, $1, $1 + 0.125) }
        let fold = ease(t, Edit.send + 0.024, Edit.send + 0.30)
        let menu = 1 - ease(t, Edit.send, Edit.send + 0.129)
        let start = ANSI.origin(row: 28, prefix: "")
        func position(_ column: Double, _ row: Double) -> CGPoint {
            point(start.x + ANSI.cell * column - Space.tight, start.y + ANSI.step * (row - 0.5))
        }
        func run(_ words: String, _ ink: ANSI, _ here: CGPoint, strength: Double, highlight: Double = 0) {
            guard strength > 0 else { return }
            let normal = self.ink(Line(0, (words, ink)), scale: ANSI.macro)
            let active = highlight > 0 ? self.ink(Line(0, (words, .bold)), scale: ANSI.macro) : normal
            draw(active, in: normal.bounds.offsetBy(dx: here.x, dy: here.y), on: camera,
                 alpha: strength * alpha, mode: .dissolve, params: vec(highlight), field: normal.texture)
        }

        run(Orbit.question, .white, position(1, 0), strength: menu)
        run("❯", .bold, position(1, 1 + travel), strength: menu)
        run("Enter to select · Esc to cancel", .dim, position(1, 6), strength: menu)
        run("✔", .green, position(0, 0), strength: ease(fold, 0.55, 1))
        let choices = ["Waxing crescent", "First quarter", Orbit.answer, "Full moon"]
        for (i, label) in choices.enumerated() {
            let selected = max(0, 1 - abs(travel - Double(i)))
            let row = Double(i + 1)
            run("\(i + 1).", .white, position(3, row), strength: menu, highlight: selected)
            let keep = label == Orbit.answer
            let here = glide(keep ? fold : 0, position(6, row), position(2, 0), bend: -Space.tight)
            run(label, .white, here, strength: keep ? 1 : menu,
                highlight: selected * (1 - ease(fold, 0.42, 0.95)))
        }
    }
}

extension Stage {
    private func window(_ branch: String, on camera: Camera, alpha: Double, shadow: Double = Desk.terminalShadow) {
        let frame = Desk.terminal
        draw(in: frame, on: camera, radius: Radius.panel, shadow: shadow, alpha: alpha, colour: Palette.sidebar)
        draw(in: frame, on: camera, radius: Radius.panel, edge: Hairline.thickness,
             alpha: alpha, colour: Palette.borderStrong, mode: .border)
        let bar = cached("terminal-header-\(branch)") {
            Artwork.render(Text(branch).font(Typography.card).foregroundStyle(ANSI.white.ink.opacity(0.85))
                .frame(width: frame.width, height: ReadmeDesktop.titleBar)
                .overlay(alignment: .leading) { Desk.controls })
        }
        draw(bar, in: bar.bounds.offsetBy(dx: frame.minX, dy: 0), on: camera, alpha: alpha)
    }

    func terminal(on camera: Camera, alpha: Double, shadow: Double = Desk.terminalShadow) {
        guard alpha > 0 else { return }
        window(Orbit.moon.branch, on: camera, alpha: alpha, shadow: shadow)
        let t = time
        var lines = Claude.transcript
        if t < Edit.ask {
            activity(on: camera, alpha: alpha)
        } else {
            if t < 39.68 { phaseMenu(on: camera, alpha: alpha) }
            lines.append(.command(30, 38.23, "Bash", "swift run orbit --phase waxing-gibbous"))
            lines.append(Line(31, at: 38.46, ("  ⎿", .dim)))
            lines.append(Line(63, at: 42.68, ("  ⎿  ", .dim), (Orbit.answer, .bold), (" · 85% illuminated", .white)))
            lines.append(Line(65, at: 43.9, ("❯ ", .dim), ("▊", .white)))
        }
        let scroll = ANSI.step * 30 * ease(t, 39.68, 40.44)
        printLines(lines, on: camera, alpha: alpha, scroll: scroll)
    }

    /// Let the next line push the indicator out of its way. The animation
    /// stays in the first cell, independent of each symbol's font fallback.
    private func activity(on camera: Camera, alpha: Double) {
        let opacity = alpha * ease(time, 14.43, 14.57)
        guard opacity > 0 else { return }
        var previous = 0, bottom = 0.0
        for line in Claude.transcript {
            bottom += Double(line.row - previous) * ease(time, line.at - 0.16, line.at + 0.072)
            previous = line.row
        }
        let spinner = ["✶", "✻", "✽", "✳", "✢", "·"][Int(8 * time) % 6]
        printLines([Line(2, (spinner, .pink)), Line(2, ("  Drawing…", .pink), ("  (esc to interrupt)", .dim))],
                   on: camera, alpha: opacity, scroll: -bottom * ANSI.step)
    }

    private func printLines(_ lines: [Line], on camera: Camera, alpha: Double, scroll: Double = 0,
                            toolbar: Double = ReadmeDesktop.titleBar, slide: Double = 0) {
        let t = time
        let frame = Desk.terminal
        let room = box(frame.minX, toolbar, frame.width, frame.height - toolbar)
        for line in lines where t >= line.at {
            let origin = point(frame.minX + Space.gap + slide, toolbar + Space.block + ANSI.step * Double(line.row) - scroll)
            if origin.y + ANSI.step < room.minY { continue }
            // The camera is nearly five times life size as the Moon emerges.
            let scale = (25...31).contains(line.row) ? ANSI.macro : 6
            let ink = ink(line, scale: scale)
            // The approved reply arrives on this row at full strength.
            let strength = line.at == Reply.lands ? alpha : alpha * ease(t, line.at, line.at + 0.075)
            if line.message {
                let fill = ease(t, 14.26, 14.43)
                draw(in: box(origin.x, origin.y, frame.width - 2 * Space.gap, ANSI.step),
                     on: camera, alpha: strength * fill, colour: ANSI.message, clip: room)
            }
            draw(ink, in: ink.bounds.offsetBy(dx: origin.x, dy: origin.y), on: camera, alpha: strength, clip: room)
            if line.at == Reply.lands {
                // Fade the prompt in without changing the text beside it.
                let leading = Reply.anchor.x - origin.x - Space.hairline
                draw(in: box(origin.x, origin.y, leading, ANSI.step), on: camera,
                     alpha: 1 - ease(t, line.at, line.at + 0.075), colour: ANSI.message)
            }
        }
    }
}

extension Stage {
    func result(on lens: Camera, alpha: Double, shadow: Double = Desk.terminalShadow) {
        let t = time
        let frame = Desk.terminal
        window(Review.task.branch, on: lens, alpha: alpha, shadow: shadow)
        let lines: [Line] = [
            Line(0, ("Codex ", .bold), ("· gpt-5.6", .white), ("  " + Review.task.worktreePath.abbreviatedHome, .dim)),
            Line(2, message: true, ("› " + Review.rule.work.prompt, .white)),
            Line(4, ("• ", .dim), (Review.question, .white)),
            Line(Reply.line, at: Reply.lands, message: true, (Reply.prefix + Review.proposal, .white)),
            Line(8, at: 69.52, ("• ", .dim), ("Ran ", .bold), ("swift run orbit --phase waxing-gibbous --both", .white)),
            Line(32, at: 70.99, ("• ", .dim), ("Ran ", .bold), ("swift test", .white)),
            Line(33, at: 71.36, ("  └ ", .dim), ("16 tests passed", .green),
                 ("  ·  8 phases, 2 hemispheres", .white)),
            Line(35, at: 71.65, ("› ", .dim), ("▊", .white)),
        ]
        printLines(lines, on: lens, alpha: alpha)
        guard t > Edit.test - 0.06 else { return }
        let atlas = cached("moon-atlas", scale: 6) { Artwork.render(Moon.atlas, scale: 6) }
        for i in 0...1 {
            let south = i == 1
            let at = point(frame.midX + (south ? 217 : -217), 436)
            let size = 342.0
            let area = box(at.x - size / 2, at.y - size / 2, size, size)
            // Print the far side a little later, as the camera clears
            // that edge of the terminal. Let both images land before the turn.
            let begin = Edit.test + (south ? 0.08 : -0.06)
            let scan = mix(-0.06, 1.26, unit(t, begin, begin + 0.49))
            let visible = ease(scan, 1, 1.25)
            let turn = unit(t, Edit.rotate, Edit.finish - 0.08)
            let speed = south ? sin(turn * .pi) : 0
            let spin = south ? .pi * (1 - cos(turn * .pi)) / 2 : 0
            draw(atlas, in: area, on: lens, alpha: alpha, colour: Palette.text, mode: .letters,
                 params: vec(1, 0.02, .pi * 0.75, 0), clip: box(scan, speed, 0, spin))
            let label = south ? "Southern sky" : "Northern sky"
            let ink = cached(label) {
                Artwork.render(Text(label).font(ANSI.font.bold()).foregroundStyle(ANSI.blue.ink).fixedSize())
            }
            draw(ink, in: ink.bounds.offsetBy(dx: at.x - ink.size.width / 2, dy: area.maxY + Space.base),
                 on: lens, alpha: alpha * visible)
        }
    }
}

extension Stage {
    /// Minimal iTerm tab chrome as in ReadmeDesktop. Both tabs use the same
    /// branch for a title and have the same working directory.
    func planets(on lens: Camera, shadow: Double) {
        let task = Orbit.lookup
        let tabHeight = 26.0
        let frame = Desk.terminal
        window(task.branch, on: lens, alpha: 1, shadow: shadow)
        func tabs(_ second: Bool) -> Plate {
            cached("tabs-\(second)") {
                let rule = Color(hex: 0x111111)
                return Artwork.render(HStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { i in
                        let front = i == (second ? 1 : 0)
                        HStack(spacing: Space.base) {
                            Text("×").opacity(0.6)
                            Text(task.branch).frame(maxWidth: .infinity)
                            Text("⌘\(i+1)").font(Typography.help).opacity(0.6)
                        }
                        .font(Typography.caption)
                        .foregroundStyle(ANSI.white.ink.opacity(front ? 0.9 : 0.5))
                        .padding(.horizontal, Space.base)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(front ? Palette.sidebar : Color.clear)
                        .overlay(alignment: .trailing) { rule.frame(width: Hairline.thickness) }
                    }
                }
                .frame(width: frame.width - 2 * Hairline.thickness, height: tabHeight)
                .background(Color(hex: 0x171717))
                .overlay(alignment: .bottom) { rule.frame(height: Hairline.thickness) })
            }
        }
        let pick = ease(time, Edit.chart, Edit.chart + 0.115)
        let bar = tabs(pick > 0)
        draw(bar, in: bar.bounds.offsetBy(dx: frame.minX + Hairline.thickness, dy: ReadmeDesktop.titleBar),
             on: lens, mode: pick == 0 || pick == 1 ? .image : .dissolve, params: vec(pick),
             field: pick == 0 || pick == 1 ? nil : tabs(false).texture)
        let tab = box(frame.midX, ReadmeDesktop.titleBar, frame.width / 2, tabHeight)
        draw(in: tab, on: lens, alpha: during(time, Edit.chart - 0.38, Edit.chart + 0.26, 0.16),
             colour: Palette.rowHover)
        // Keep the title and tab strip pinned. Both transcripts travel
        // inside the same viewport, with no superimposed lines of type.
        let x = ease(time, Edit.chart, Edit.chart + Edit.slideDuration)
        let toolbar = ReadmeDesktop.titleBar + tabHeight
        if x < 1 { printLines(output(false), on: lens, alpha: 1 - 0.59 * x, toolbar: toolbar, slide: -x * 118) }
        if x > 0 {
            let shift = (1 - x) * frame.width
            let room = box(frame.minX, toolbar, frame.width, frame.height - toolbar)
            if x < 1 {
                let edge = frame.maxX - frame.width * x
                let shade = sin(.pi * x)
                draw(in: room.offsetBy(dx: shift, dy: 0), on: lens, shadow: Space.margin,
                     colour: Palette.sidebar, clip: room)
                draw(in: box(edge, toolbar, Hairline.thickness, room.height), on: lens, alpha: 0.54 * shade,
                     colour: Palette.borderStrong, clip: room)
            }
            printLines(output(true), on: lens, alpha: 1, toolbar: toolbar, slide: shift)
            chart(on: lens, slide: shift)
        }
    }

    private func output(_ second: Bool) -> [Line] {
        let path = "  " + Orbit.lookup.worktreePath.abbreviatedHome
        return second ? [
            Line(0, ("Claude Code ", .pink), ("· Opus", .white), (path, .dim)),
            Line(2, message: true, ("❯ Run the planet chart in color.", .white)),
            .command(4, 0, "Bash", "swift run orbit --planets --color"),
            Line(5, ("  ⎿", .dim)),
            Line(31, at: 23.38, ("❯ ", .dim), ("▊", .white)),
        ] : [
            Line(0, ("Codex ", .bold), ("· gpt-5.6", .white), (path, .dim)),
            Line(2, message: true, ("› Plot all eight planets in the terminal.", .white)),
            Line(4, ("• ", .dim), ("Edited ", .bold), ("Sources/Orbit/Planets.swift ", .file),
                 ("(+45 ", .green), ("−12)", .pink)),
            Line(5, ("    22 −      let rows = system.planets", .pink)),
            Line(6, ("    22 +      let rows = system.planets.chunked(into: 4)", .green)),
            Line(7, ("    23 +      for row in rows {", .green)),
            Line(8, ("    24 +          print(chart.draw(row, color: color))", .green)),
            Line(9, ("    25 +      }", .green)),
            Line(11, ("• ", .dim), ("Ran ", .bold), ("swift test", .white)),
            Line(12, ("  └ ", .dim), ("12 tests passed", .green)),
            Line(14, ("• ", .dim), ("The chart fits in two rows of four.", .white)),
            Line(15, ("  Try ", .dim), ("swift run orbit --planets --color", .blue)),
            Line(17, ("› ", .dim), ("▊", .white)),
        ]
    }

    private func chart(on lens: Camera, slide: Double) {
        let frame = Desk.terminal
        let atlas = cached("moon-atlas", scale: 6) { Artwork.render(Moon.atlas, scale: 6) }
        let hot = ANSI.pink.ink.mix(with: ANSI.yellow.ink, by: 0.51)
        let cold = ANSI.blue.ink.mix(with: ANSI.lilac.ink, by: 0.4)
        let sky = Palette.accent.mix(with: ANSI.blue.ink, by: 0.24)
        let planets: [(String, Color, Color)] = [
            ("Mercury", ANSI.dim.ink, ANSI.white.ink), ("Venus", hot, ANSI.yellow.ink),
            ("Earth", sky, ANSI.green.ink), ("Mars", ANSI.pink.ink, hot),
            ("Jupiter", hot, ANSI.white.ink), ("Saturn", hot, ANSI.yellow.ink),
            ("Uranus", ANSI.blue.ink, ANSI.white.ink), ("Neptune", sky, cold)
        ]
        let spin = mix(-1.3, 1.53, ease(time, Edit.chart - 0.81, 23.38))
        for (i, p) in planets.enumerated() {
            let x = frame.midX + slide + (Double(i % 4) - 1.5) * 219
            let y = i < 4 ? 267.0 : 505.0
            let size = 215.0
            let area = box(x - size / 2, y - size / 2, size, size)
            var swatch = p.2.rgba
            swatch.w = Float(i)
            draw(atlas, in: area, on: lens, colour: p.1, mode: .planet, params: swatch, clip: frame, at: spin)
            let label = cached("label-\(p.0)") {
                Artwork.render(Text(p.0).font(ANSI.font.bold()).foregroundStyle(ANSI.white.ink).fixedSize())
            }
            draw(label, in: label.bounds.offsetBy(dx: x - label.size.width / 2, dy: y + (i < 4 ? 84 : 117)), on: lens, clip: frame)
        }
    }
}
