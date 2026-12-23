import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm

/// The stack's glass marks, worked out from their turn alone.
@MainActor struct StackGlassTests {
    private static let marks: [StackMark] = StackSign.allCases.map(StackMark.sign) + SessionAgent.allCases.filter { $0 != .shell }.map(StackMark.agent)
        + [Palette.jira, Palette.gitlab, Palette.github].map(StackMark.brand)
    /// The furthest a mark leans past upright: `Motion.assemble` passes its goal by a fortieth.
    private static let lean = 1.03

    /// Position and size are measured on the outlines, so no mark stands off the others' centre.
    @Test func everyMarkStandsInTheSameMiddle() {
        for mark in Self.marks {
            let box = mark.glass.bounds(at: 1)
            #expect(abs(box.midX - GlassMark.middle.x) < 0.5 && abs(box.midY - GlassMark.middle.y) < 0.5, "\(mark): \(box)")
            #expect((95...175).contains(sqrt(box.width * box.height)) && box.height <= 152.5, "\(mark): \(box)")
        }
    }

    /// Lying, the whole mark is on its sheet's face.
    @Test func everyMarkLiesOnItsSheet() {
        for mark in Self.marks {
            let glass = mark.glass, foot = glass.foot(at: 0)
            for pane in glass.panes {
                let points = pane.outlines(at: 0, in: pane.pose(at: 0, reach: glass.reach)).joined()
                #expect(points.allSatisfy { StackLines.face.contains(CGPoint(x: foot.x + glass.scale * $0.x, y: foot.y + glass.scale * $0.y)) }, "\(mark)")
            }
        }
    }

    /// The header cuts what leaves it, so a mark that belongs on its sheet has to stay inside, on its way up too.
    @Test func noMarkIsCutByTheHeader() {
        let scale = Pane.stack / PaneStack.width
        for mark in Self.marks {
            for turn in stride(from: 0, through: Self.lean, by: 0.01) {
                let box = mark.glass.bounds(at: turn)
                #expect(Pane.stackTop + box.minY * scale >= 0 && Pane.stackTop + box.maxY * scale <= Pane.header, "\(mark) at \(turn): \(box)")
            }
        }
    }

    /// Every part reaches its end at one turn, still moving, and passes it as fast as it came: the spring's overshoot is
    /// the end of the rise. A part that stopped there would sway once more after it.
    @Test func theRiseIsOneMovement() {
        let step = 0.0001
        for late in stride(from: 0, through: 0.4, by: 0.05) {
            func speed(_ turn: Double) -> Double { (GlassMotion.arrive(turn + step, late: late) - GlassMotion.arrive(turn, late: late)) / step }
            #expect(GlassMotion.arrive(0, late: late) == 0 && abs(GlassMotion.arrive(1, late: late) - 1) < 1e-9)
            #expect(speed(1 - step) > 1.4 && abs(speed(1 - step) - speed(1)) < 0.01, "a jolt at the end, \(late) late")
            var last = GlassMotion.arrive(0, late: late)
            for turn in stride(from: 0.005, through: Self.lean, by: 0.005) {
                let at = GlassMotion.arrive(turn, late: late)
                #expect(at >= last && at - last < 0.05, "back or a jump at \(turn), \(late) late")
                last = at
            }
        }
    }

    /// Continue and Back are one move in two directions, and a move can stop anywhere: nothing may jump on the way.
    @Test func noPaneJumps() {
        for mark in Self.marks {
            var last = mark.glass.bounds(at: 0)
            for turn in stride(from: 0.005, through: 2, by: 0.005) {
                let box = mark.glass.bounds(at: turn)
                let moved = max(abs(box.minX - last.minX), abs(box.maxX - last.maxX), abs(box.minY - last.minY), abs(box.maxY - last.maxY))
                #expect(moved < 4, "\(mark) at \(turn): \(moved)")
                last = box
            }
        }
    }

    /// A detail that moves is one outline whose points move, not another outline each time.
    @Test func everyOutlineKeepsItsPoints() {
        for mark in Self.marks {
            for (i, pane) in mark.glass.panes.enumerated() {
                for shape in [pane.shape] + pane.inks.map(\.shape) {
                    let points = shape(1).map(\.count)
                    #expect(stride(from: 0, through: 1.05, by: 0.05).allSatisfy { shape($0).map(\.count) == points }, "\(mark), pane \(i)")
                }
            }
        }
    }

    /// A monochrome logo lights its glass in the ink it is drawn in; the others in their own colour.
    @Test func everyLogoLightsItsGlass() {
        let lights: [(StackMark, Color)] = [
            (.agent(.claude), Palette.claude.color), (.agent(.codex), Palette.text), (.agent(.agy), Palette.antigravity), (.agent(.pi), Palette.text),
            (.brand(Palette.jira), Palette.jira.color), (.brand(Palette.gitlab), Palette.gitlab.color), (.brand(Palette.github), Palette.text),
        ]
        for (mark, light) in lights {
            #expect(mark.glass.glow == light, "\(mark)")
            #expect(mark.glass.panes.compactMap(\.logo).map(\.glow) == [light], "\(mark)")
        }
    }

    /// The large stack only where a form's many steps end before it; under that the small one, which ends above them.
    @Test(arguments: [608, Pane.stackBeside - 1, Pane.stackBeside, Pane.columns - 1, Pane.columns, 1080, 1536])
    func manySteps(width: CGFloat) {
        let measures = PaneMeasures(width), names = SignalModel.stepNames
        let steps = names.map { Step(name: $0, canAdvance: true) }
        let rail = NSHostingView(rootView: PaneSteps(steps: steps, step: steps.count, isNarrow: measures.isNarrow, onSelect: { _ in })).fittingSize.width
        if width < Pane.stackBeside {
            #expect(Pane.stackTop + Pane.stackSmall * PaneStack.height / PaneStack.width <= Pane.header - Pane.rail)
        } else {
            #expect(measures.edge + rail <= width - measures.edge - Pane.stack, "the steps end at \(measures.edge + rail)")
        }
    }
}
