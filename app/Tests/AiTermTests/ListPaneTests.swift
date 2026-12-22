import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// A list's rows in the pane window: one line in columns in a wide pane, two lines in a narrower one, saying the same.
@MainActor @Suite(.serialized) struct ListPaneTests {
    @Test func fixedColumnsKeepTheirWidthAndTheRestShareWhatIsLeft() {
        #expect(ListColumns.widths([.share(3), .fixed(100), .share(2)], line: 624, spacing: 12) == [300, 100, 200])
        #expect(ListColumns.widths([.fixed(100), .share(1)], line: 80, spacing: 12) == [100, 0], "never a negative width")
    }

    @Test func aRowsTitleTakesTheWholeLineWithNothingAfterIt() {
        #expect(CaptionedLine.widths(title: 600, caption: 0, line: 400, spacing: 12).title == 400)
        #expect(CaptionedLine.widths(title: 600, caption: 300, line: 400, spacing: 12, share: 0.6).caption == 240)
    }

    /// Every width says a signal's issue whole, its next run and that it is switched off, and an archived task's branch.
    @Test(arguments: [Sheet.paneWidth, Pane.columns, 1080, Pane.wide] as [CGFloat]) func everyWidthSaysTheSame(_ width: CGFloat) throws {
        let rows: [SignalsSheetModel.Row] = [
            .init(id: UUID(), mark: ProviderIcon.source(of: .gitLab), name: "Failing", detail: "Reviews", detailIsQuery: false,
                  state: .issue("Can’t read GitLab.", detail: ["Can’t read GitLab: 401."]), switchedOff: false, canMoveUp: false, canMoveDown: true),
            .init(id: UUID(), mark: ProviderIcon.source(of: .schedule), name: "Weekly", detail: "0 9 * * 1", detailIsQuery: true,
                  state: .schedule("Next run: 30 Nov 2026 09:00"), switchedOff: false, canMoveUp: true, canMoveDown: true),
            .init(id: UUID(), mark: ProviderIcon.source(of: .jira), name: "Off", detail: "Tickets", detailIsQuery: false,
                  state: .switchedOff, switchedOff: true, canMoveUp: true, canMoveDown: false),
        ]
        let signals = spoken(SignalsSheet(model: SignalsSheetModel(section: .operator, rows: { rows })), width: width)
        for said in ["Can’t read GitLab: 401.", "Next run: 30 Nov 2026 09:00", "switched off", "Reviews", "0 9 * * 1"] {
            #expect(signals.contains { $0.contains(said) }, "\(said) at \(width)")
        }
        let task = TaskItem.make(project: UUID(), title: "Login flow", branch: "feat/login", worktreePath: "/w", createdAt: Date())
        let entry = ArchiveSearch.Entry(archived: ArchivedTask(task: task, archivedAt: Date()), projectName: "atlas", provider: .git)
        let archive = spoken(ArchiveSheet(model: ArchiveSheetModel(entries: { [entry] }, restore: { _ in }, remove: { _ in })), width: width)
        for said in ["Login flow", "atlas", "feat/login"] { #expect(archive.contains { $0.contains(said) }, "\(said) at \(width)") }
    }

    /// What VoiceOver finds in the list: every label and value.
    private func spoken(_ list: some View, width: CGFloat) -> [String] {
        let host = testHost(list, size: CGSize(width: width, height: 700))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        return AccessibilityTree.with {
            AccessibilityTree.elements(host).flatMap { node in
                [AccessibilityTree.label(of: node), AccessibilityTree.value(.value, getter: "accessibilityValue", of: node) as? String].compactMap { $0 }
            }
        }
    }
}
