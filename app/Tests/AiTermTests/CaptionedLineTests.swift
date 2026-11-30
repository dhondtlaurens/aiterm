import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermTestSupport
@testable import AiTerm

/// A list sheet row's title line with a caption: the title cuts first, the caption stays whole up to a third of the
/// line and is cut to that third beyond it.
@MainActor
struct CaptionedLineTests {
    @Test func aShortCaptionStaysWholeAndTheTitleTakesTheRest() {
        let split = CaptionedLine.widths(title: 600, caption: 90, line: 400, spacing: 12)
        #expect(split.caption == 90)
        #expect(split.title == CGFloat(298))
    }

    @Test func aShortTitleKeepsItsOwnWidth() {
        let split = CaptionedLine.widths(title: 80, caption: 90, line: 400, spacing: 12)
        #expect(split.title == 80)
        #expect(split.caption == 90)
    }

    @Test func aCaptionLongerThanAThirdIsCutToTheThird() {
        let split = CaptionedLine.widths(title: 600, caption: 300, line: 420, spacing: 12)
        #expect(split.caption == CGFloat(140))
        #expect(split.title == CGFloat(268))
    }

    /// Hosted: the caption ends on the line's trailing edge, whole beside a short title and beside one that is cut,
    /// and a caption past a third of the line is cut to it.
    @Test func hostedCaptionsEndOnOneEdgeAndTheTitleIsWhatIsCut() {
        let line: CGFloat = 420
        let long = String(repeating: "Checkout payment retry with a much longer title ", count: 3)
        let short = measure(title: "Login flow", caption: "acme-storefront", line: line)
        let cut = measure(title: long, caption: "acme-storefront", line: line)
        let wide = measure(title: long, caption: String(repeating: "a-very-long-project-folder-", count: 4), line: line)

        #expect(abs(short.caption.maxX - line) < 0.5)
        #expect(abs(cut.caption.maxX - line) < 0.5)
        #expect(abs(cut.caption.width - short.caption.width) < 0.5, "the caption stays whole beside a long title")
        #expect(cut.title.maxX <= cut.caption.minX - Space.gap + 0.5, "the title stops a gap before the caption")
        // A cut text ends on a whole glyph and its ellipsis, so it fills what it is offered to within one character.
        #expect(wide.caption.width <= line / 3 + 0.5, "a long caption is cut to a third of the line")
        #expect(wide.caption.width >= line / 3 - Self.character, "a long caption is cut to a third of the line")
        #expect(wide.title.width >= line * 2 / 3 - Space.gap - Self.character, "the title keeps the rest")
        #expect(wide.title.maxX <= wide.caption.minX - Space.gap + 0.5)
    }

    /// One character's width at the row's sizes, the most a cut line falls short of what it is offered.
    private static let character: CGFloat = 8

    private final class Frames { var title = CGRect.zero, caption = CGRect.zero }

    private func measure(title: String, caption: String, line: CGFloat) -> (title: CGRect, caption: CGRect) {
        let frames = Frames()
        let view = CaptionedLine(spacing: Space.gap) {
            Text(title).font(Typography.body).lineLimit(1)
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { frames.title = proxy.frame(in: .named("line")) }
                })
            Text(caption).font(Typography.help).lineLimit(1).truncationMode(.middle)
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { frames.caption = proxy.frame(in: .named("line")) }
                })
        }
        .frame(width: line, alignment: .leading)
        .coordinateSpace(name: "line")
        let host = testHost(view, size: CGSize(width: line, height: 40))
        settle(host) { frames.title.width > 0 && frames.caption.width > 0 }
        return (frames.title, frames.caption)
    }
}
