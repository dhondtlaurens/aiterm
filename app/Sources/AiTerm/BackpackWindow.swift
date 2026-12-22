import AppKit
import SwiftUI
import AiTermCore

/// Backpack Mode's window. Closing it is its Cancel, which stops a connect's retries; once it is safe to close the lid
/// there is nothing left to cancel, and closing leaves the mode on, as Done does.
@MainActor
final class BackpackWindow {
    let form: FormWindow

    init(controller: AppController, makeWindow: @escaping @MainActor () -> NSWindow = FormWindow.standardWindow) {
        form = FormWindow(title: BackpackSheetPresentation.title, makeWindow: makeWindow, closed: { [weak controller] in controller?.sheets.backpackClosed() })
        controller.sheets.showBackpack = { [weak self] in self?.show($0) }
    }

    private func show(_ model: BackpackSheetModel) {
        form.open(BackpackSheet(model: model), cancel: { if !model.isSafe { model.cancel() } })
    }
}
