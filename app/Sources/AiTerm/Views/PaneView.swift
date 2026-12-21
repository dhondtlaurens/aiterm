import SwiftUI
import AiTermUI

/// A draft's form as the pane window draws it: the form's own `SheetLayout`, unchanged, as a card centred
/// `Sheet.paneInset` below the window's top, on the plain sidebar ground. In a frame narrower than `Sheet.paneWidth`
/// the card keeps its width and the ground scrolls sideways, so every field and action stays in reach.
struct PaneView: View {
    let draft: PaneCoordinator.Draft
    let close: FormClose

    var body: some View {
        GeometryReader { frame in
            ScrollView([.horizontal, .vertical]) {
                form
                    .cardChrome()
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Sheet.paneInset)
                    .frame(minWidth: frame.size.width, minHeight: frame.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .ignoresSafeArea()
        .background(Palette.sidebar)
        // A form keeps the standard scale, as a sheet does: its switches and checkboxes are AppKit's own.
        .interfaceScale(.standard)
        .surface(.sheet)
        .environment(\.formClose, close)
    }

    @ViewBuilder private var form: some View {
        switch draft.form {
        case .newTask(let model): NewTaskSheet(model: model)
        }
    }
}
