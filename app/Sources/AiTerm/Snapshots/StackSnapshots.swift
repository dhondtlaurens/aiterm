#if DEBUG
import SwiftUI
import AiTermCore
import AiTermUI

/// The stack's marks: every one standing, at both sizes, and lying, and a few on their way up and out.
@MainActor enum StackSnapshots {
    static let marks: [StackMark] = StackSign.allCases.map(StackMark.sign) + SessionAgent.allCases.filter { $0 != .shell }.map(StackMark.agent)
        + [Palette.jira, Palette.gitlab, Palette.github].map(StackMark.brand)

    static var all: [Snapshot] {
        [Snapshot("stack-marks.png") { sheet(marks, turns: [1], across: 6) },
         Snapshot("stack-marks-small.png") { sheet(marks, turns: [1], across: 6, width: Pane.stackSmall) },
         Snapshot("stack-marks-lying.png") { sheet(marks, turns: [0], across: 6) },
         Snapshot("stack-way-up.png") {
             sheet([.sign(.clock), .sign(.branch), .sign(.agents), .sign(.folder)] + marks.suffix(3).prefix(1),
                   turns: [0, 0.2, 0.4, 0.55, 0.7, 0.85, 1, 1.06, 1.3, 1.6], across: 10)
         }]
    }

    /// Each mark on a sheet of its own, as large as in a header.
    private static func sheet(_ marks: [StackMark], turns: [Double], across: Int, width: CGFloat = Pane.stack) -> some View {
        let cells = marks.flatMap { mark in turns.map { (mark, $0) } }
        return VStack(spacing: 0) {
            ForEach(Array(stride(from: 0, to: cells.count, by: across)), id: \.self) { start in
                HStack(spacing: 0) {
                    ForEach(start..<min(start + across, cells.count), id: \.self) { at in
                        ZStack {
                            StackPlate(guides: 0, isSeen: true)
                            GlassMarkView(turn: cells[at].1, mark: cells[at].0)
                        }
                        .frame(width: width, height: Pane.header)
                    }
                }
            }
        }
        .fixedSize().background(Palette.sidebarFooter).surface(.header)
    }
}
#endif
