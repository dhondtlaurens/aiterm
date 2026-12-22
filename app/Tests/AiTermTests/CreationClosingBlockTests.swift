import AiTermTestSupport
import AiTermUI
import SwiftUI
import Testing
@testable import AiTerm

/// The closing block is a box, not a control: it takes the box's corner.
@MainActor
@Suite(.serialized) struct CreationClosingBlockTests {
    @Test func itIsDrawnAsABox() {
        let size = CGSize(width: 240, height: 60)
        let block = CreationClosingBlock { Color.clear }
        #expect(drawnCorner(of: block, size: size, among: [Radius.chip, Radius.control, Radius.group, Radius.panel]) == Radius.group)
    }
}
