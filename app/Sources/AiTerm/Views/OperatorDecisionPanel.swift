import AppKit
import SwiftUI
import AiTermCore
import AiTermUI

/// A separate nonmodal window keeps the sidebar's Pause control available while a decision waits.
struct OperatorDecisionPanel: View {
    @Bindable var decisions: OperatorUserDecisions
    let close: () -> Void

    private var selected: String { decisions.selected ?? decisions.reviewable.first?.id ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Space.block) {
                HStack(spacing: Space.base) {
                    Text("Review Decisions").font(Typography.title).foregroundStyle(Palette.text)
                    Spacer()
                    Button { dismiss() } label: { Text("×").font(Typography.body).foregroundStyle(Palette.muted) }
                        .buttonStyle(.plain).frame(width: Size.menuRow, height: Size.menuRow).accessibilityLabel("Close decision panel")
                }
                VStack(alignment: .leading, spacing: Space.snug) {
                    Text("Decision").font(Typography.label).foregroundStyle(Palette.muted)
                    Select(values: decisions.reviewable.map(\.id), selection: Binding(get: { selected }, set: { decisions.selected = $0 }), label: { id in
                        decisions.decisions.first(where: { $0.id == id }).map { decisions.label($0) } ?? ""
                    })
                }
            }.padding(.horizontal, Space.margin).padding(.top, Space.section).padding(.bottom, Space.block)
            Hairline()
            if let presentation = decisions.presentation(for: selected) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.block) {
                        HStack(spacing: Space.snug) {
                            Image(systemName: "circle.fill").font(Typography.micro)
                                .foregroundStyle(decisions.available.contains(selected) ? Palette.green : Palette.amber)
                            Text(status(presentation)).font(Typography.help).foregroundStyle(Palette.muted)
                        }
                        Text(verbatim: OperatorDecisionText(presentation.decision.text).text).font(Typography.label).foregroundStyle(Palette.text)
                        ForEach(Array(presentation.decision.details.enumerated()), id: \.offset) { _, detail in
                            VStack(alignment: .leading, spacing: Space.snug) {
                                let display = OperatorDecisionText(detail.text, code: detail.code)
                                Text(verbatim: OperatorDecisionText(detail.label).text + (display.escaped ? " (escaped)" : "")).font(Typography.label).foregroundStyle(Palette.muted)
                                if detail.code {
                                    Text(verbatim: display.text).font(Typography.mono).foregroundStyle(Palette.text)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(Space.gap)
                                        .background(Palette.codeBackground, in: RoundedRectangle(cornerRadius: Radius.control))
                                } else {
                                    Text(verbatim: display.text).font(Typography.body).foregroundStyle(Palette.text)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        if !presentation.decision.reason.isEmpty {
                            Hairline()
                            VStack(alignment: .leading, spacing: Space.snug) {
                                let display = OperatorDecisionText(presentation.decision.reason)
                                Text(display.escaped ? "Operator / Oracle context (escaped)" : "Operator / Oracle context").font(Typography.label).foregroundStyle(Palette.muted)
                                Text(verbatim: OperatorDecisionText(presentation.decision.reason).text).font(Typography.help).foregroundStyle(Palette.muted)
                            }
                        }
                    }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.margin).padding(.vertical, Space.block)
                }
                Hairline()
                HStack(spacing: Space.base) {
                    Button { dismiss() } label: { HStack(spacing: Space.base) { Text("Not Now"); Kbd("↩", "⎋") } }
                        .buttonStyle(.push(.secondary)).keyboardShortcut(.return, modifiers: [])
                    Spacer()
                    Button("Decline") { presentation.respond(.decline) }.buttonStyle(.push(.secondary))
                    Button("Approve Once") { presentation.respond(.approve) }
                        .buttonStyle(.push(.primary)).disabled(!presentation.canApprove)
                        .opacity(presentation.canApprove ? 1 : Opacity.disabled)
                }.padding(.horizontal, Space.margin).padding(.vertical, Space.block)
            } else {
                VStack(alignment: .leading, spacing: Space.block) {
                    Text("No decision is waiting here.").font(Typography.body).foregroundStyle(Palette.text)
                    Text("The action may have finished, been withdrawn, or changed. Read the Operator’s current status.")
                        .font(Typography.help).foregroundStyle(Palette.muted)
                    Spacer()
                    Button("Not Now") { dismiss() }.buttonStyle(.push(.secondary)).keyboardShortcut(.return, modifiers: [])
                }.frame(maxWidth: .infinity, alignment: .leading).padding(Space.margin)
            }
        }
        .frame(width: Sheet.width, height: Sheet.height).background(Palette.surface).surface(.sheet)
        .interfaceScale(.standard).preferredColorScheme(.dark)
        .sheetEscapeKey(closeList: { false }, cancel: dismiss)
        .onChange(of: decisions.showing) { _, showing in if !showing { close() } }
    }
    private func dismiss() { decisions.dismiss() }
    private func status(_ value: OperatorUserDecisions.Presentation) -> String {
        decisionStatus(value) + (value.decision.usesEscapedText
            ? ". Fields marked escaped use Unicode escapes; literal backslashes are doubled. Approval uses the original characters." : "")
    }
    private func decisionStatus(_ value: OperatorUserDecisions.Presentation) -> String {
        if decisions.available.contains(value.decision.id) { return "Approved once · waiting for the Operator" }
        switch value.decision.state {
        case .declined: return value.canApprove ? "Declined · approve only if you choose to reconsider"
            : "Declined · waiting for a current action before reconsideration"
        case .invalidated: return "The action or authority changed · waiting for a fresh proposal"
        default: return value.canApprove ? "Waiting for your decision" : "Approval unavailable while the Operator is paused or the action is changing"
        }
    }
}

@MainActor final class OperatorDecisionPanelPresenter: NSObject, NSWindowDelegate {
    private(set) var panel: NSPanel?
    private let decisions: OperatorUserDecisions
    private let present: (NSPanel) -> Void
    init(decisions: OperatorUserDecisions, present: @escaping (NSPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }) {
        self.decisions = decisions; self.present = present
    }

    func show() {
        decisions.review()
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Sheet.width, height: Sheet.height),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.title = "Review Decisions"; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
            panel.standardWindowButton(.closeButton)?.isHidden = true
            panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
            panel.standardWindowButton(.zoomButton)?.isHidden = true
            panel.appearance = NSAppearance(named: .darkAqua); panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: OperatorDecisionPanel(decisions: decisions, close: { [weak self] in self?.close() }))
            panel.delegate = self; panel.center(); self.panel = panel
        }
        if let panel { present(panel) }
    }
    func close() { panel?.orderOut(nil) }
    func windowWillClose(_ notification: Notification) { decisions.dismiss() }
    isolated deinit { panel?.orderOut(nil) }
}
