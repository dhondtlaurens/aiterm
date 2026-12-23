import AppKit
import SwiftUI

public extension View {
    /// ← and → move `selection` among a row of tabs once it has the keyboard, stopping at the ends and passing what
    /// cannot be picked; every other key goes on to what the row stands in. `ringed` is true while the keyboard brought
    /// the focus there (⇥) or is using it: not for the focus a sheet hands its first control as it opens, nor for a click,
    /// after which the caller puts it back to false.
    func tabKeys<Value: Hashable>(_ values: [Value], selection: Binding<Value>, ringed: Binding<Bool>,
                                  isSelectable: @escaping (Value) -> Bool = { _ in true }) -> some View {
        modifier(TabKeys(values: values, selection: selection, ringed: ringed, isSelectable: isSelectable))
    }
}

struct TabKeys<Value: Hashable>: ViewModifier {
    let values: [Value]
    @Binding var selection: Value
    @Binding var ringed: Bool
    let isSelectable: (Value) -> Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            // A row of tabs answers to ← and → as a segmented control does; reached by ⇥, it would otherwise do nothing.
            .focusable()
            .focused($focused)
            // SwiftUI otherwise adds its own compositor-drawn halo as well as the house focus ring.
            .focusEffectDisabled()
            .onChange(of: focused) { _, now in ringed = now && tabbedIn(NSApp.currentEvent) }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                ringed = true
                if let next = SelectionStep.next(from: selection, by: press.key == .leftArrow ? -1 : 1, in: values, isSelectable: isSelectable) {
                    selection = next
                }
                return .handled
            }
    }
}

/// Whether `event`, the one being handled as focus arrives, is ⇥ or ⇧⇥: focus the keyboard moved.
func tabbedIn(_ event: NSEvent?) -> Bool { event?.type == .keyDown && event?.keyCode == 48 }
