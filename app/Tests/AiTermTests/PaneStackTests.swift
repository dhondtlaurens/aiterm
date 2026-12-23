import Foundation
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm

/// The stack's sheets, worked out from the position alone.
@MainActor struct PaneStackTests {
    @Test func atRestTheStepsSheetIsOnTopAndTheRestLieUnderIt() {
        let top = StackGeometry.place(of: 1, at: 1), under = StackGeometry.place(of: 2, at: 1), gone = StackGeometry.place(of: 0, at: 1)
        #expect(top == .init(offset: 0, opacity: 1, guides: 1))
        #expect(under.offset > 0 && under.opacity < 1 && under.guides == 0)
        #expect(gone.offset < 0 && gone.opacity == 0, "it left upward")
    }

    /// Continue and Back are one move in two directions: there is one place for a form at a position, so what is asked
    /// here is that nothing jumps on the way.
    @Test func movingASheetIsContinuous() {
        var last = StackGeometry.place(of: 1, at: 0)
        for at in stride(from: 0.01, through: 3, by: 0.01) {
            let place = StackGeometry.place(of: 1, at: at)
            #expect(place.offset <= last.offset + 0.001, "always upward, at \(at)")
            #expect(abs(place.offset - last.offset) < 2 && abs(place.opacity - last.opacity) < 0.04, "no jump at \(at)")
            last = place
        }
    }

    /// A spring may pass its goal a little, and a far form is out of sight.
    @Test func placesOutsideTheStepsHold() {
        #expect(StackGeometry.place(of: 0, at: -0.05).offset > 0)
        #expect(StackGeometry.place(of: 9, at: 0).opacity == 0)
        #expect(StackGeometry.place(of: 0, at: 9).opacity == 0)
    }

    @Test func reduceMotionSwapsInPlace() {
        for motion in [Motion.turn, Motion.assemble, Motion.settle] {
            #expect(PaneStack.animation(motion, reduceMotion: true) == nil)
            #expect(PaneStack.animation(motion, reduceMotion: false) == motion)
        }
    }
}

/// Where an open list goes in its frame.
@MainActor struct FieldListPlaceTests {
    private let room = CGRect(x: 0, y: 0, width: 600, height: 400)

    @Test func itHangsBelowWhenItFits() {
        let frame = FieldListPlace.frame(anchor: CGRect(x: 100, y: 50, width: 300, height: 28), size: CGSize(width: 300, height: 150), in: room)
        #expect(frame == CGRect(x: 100, y: 82, width: 300, height: 150))
    }

    @Test func theLastFieldsListOpensAboveIt() {
        let field = CGRect(x: 100, y: 340, width: 300, height: 28)
        let frame = FieldListPlace.frame(anchor: field, size: CGSize(width: 300, height: 150), in: room)
        #expect(frame.maxY == field.minY - 4 && frame.height == 150)
    }

    /// Too tall either way: it takes the side with more room, all of it, and scrolls.
    @Test func aTallListNeverLeavesTheFrame() {
        for y in stride(from: CGFloat(0), through: 372, by: 12) {
            let field = CGRect(x: 100, y: y, width: 300, height: 28)
            let frame = FieldListPlace.frame(anchor: field, size: CGSize(width: 300, height: 900), in: room)
            #expect(room.contains(frame) && !frame.intersects(field), "field at \(y)")
            #expect(frame.height >= 170, "the roomier side, at \(y)")
        }
    }

    @Test func aWideListIsPulledInsideTheFrame() {
        let frame = FieldListPlace.frame(anchor: CGRect(x: 500, y: 50, width: 80, height: 28), size: CGSize(width: 400, height: 100), in: room)
        #expect(room.contains(frame) && frame.width == 400)
    }
}
