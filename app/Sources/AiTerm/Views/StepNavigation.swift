import SwiftUI
import AiTermUI

/// One step of a `SteppedPane`, as its form sees it this render.
struct Step {
    /// The stepper's label for it.
    let name: String
    /// Whether Continue, or the create button on the last step, is enabled.
    let canAdvance: Bool
    /// Why this step cannot advance, shown while no create is running.
    var whyNot: String? = nil
    /// Closes the step's open list or popup, one per call, and says whether there was one.
    var closeList: () -> Bool = { false }
    /// What was chosen in the step, said in the header once it is done, and the mark on its sheet of the stack.
    var picked: String? = nil
    var mark = StackMark.sign(.prompt)
    /// Whether something follows from this step that a card of its own says.
    var hasFollowing = false
    /// Whether the step's one field takes the height a pane has left: the prompt.
    var fills = false
}

/// How a stepped form moves and closes: the one place its navigation, keys and dismissal live.
///
/// Keys: ⎋ closes the current step's open list, and with none open hands the keyboard back to the sidebar, the draft
/// kept; ⌘↩ is the primary button's (Continue, then the create label) while the step can advance; ⌘1…⌘n go back to a
/// completed step. A plain ↩ stays with the focused control. Leaving a step closes its lists, as a click on the form's
/// ground does, so a step is always found as a fresh form has it.
@MainActor
struct StepNavigation {
    let steps: [Step]
    @Binding var step: Int
    /// Whether a create is running, read when a key or button acts: SwiftUI can keep a key's action
    /// from an earlier render, so a value captured then would be stale.
    let creating: () -> Bool
    let create: () async -> Bool
    /// The pane window's: Cancel discards the draft, a create closes it, ⎋ leaves it. None in a drawing.
    let formClose: FormClose?

    /// Only a step already done can be gone back to by a click or its number.
    static func canNavigate(from step: Int, to target: Int, count: Int) -> Bool {
        target > 0 && target < step && target <= count
    }

    /// The steps as VoiceOver reads them, in one sentence: "Step 2 of 3, Agent".
    static func accessibilityLabel(step: Int, names: [String]) -> String {
        let name = names.indices.contains(step - 1) ? ", \(names[step - 1])" : ""
        return "Step \(step) of \(names.count)\(name)"
    }

    var current: Step {
        steps.indices.contains(step - 1) ? steps[step - 1] : Step(name: "", canAdvance: false)
    }

    /// Every list the current step has open.
    func closeLists() { while current.closeList() {} }

    func cancel() {
        guard !creating() else { return }
        formClose?.cancel()
    }

    /// ⎋ with no list open: the draft stays, and the sidebar takes the keyboard.
    func escape() { formClose?.leave() }

    func back() {
        guard !creating(), step > 1 else { return }
        closeLists(); step -= 1
    }

    func navigate(_ target: Int) {
        guard !creating(), Self.canNavigate(from: step, to: target, count: steps.count) else { return }
        closeLists(); step = target
    }

    /// The failure's fix and the create it stopped, from whichever step: once every step has what that create needs, since
    /// the fix changes the repository.
    var canFix: Bool { !creating() && steps.allSatisfy(\.canAdvance) }

    func run(_ fix: FooterFix) {
        guard canFix, fix.isReady else { return }
        closeLists()
        Task { if await fix.run() { formClose?.done() } }
    }

    /// The primary button's action, and ⌘↩'s: its `enabled` gates both, so the keycaps never
    /// advertise a key that does nothing. The create is awaited past the key's event before the form closes.
    func advance() {
        guard !creating() else { return }
        closeLists()
        if step < steps.count { step += 1; return }
        Task {
            guard await create() else { return }
            formClose?.done()
        }
    }
}

/// What puts a failed create right: a button beside Cancel, which runs the fix and the create it stopped, and closes the
/// form when that create went through. It has no key, since it changes the repository.
struct FooterFix {
    let title: String, help: String
    /// Whether what it asks for over the buttons is filled in.
    var isReady = true
    let run: () async -> Bool
}

/// A stepped form's footer: its `notices` over one row of Cancel, a failure's `fix` beside it, then Back from step 2 and
/// the primary: Continue, or the create label on the last step, where it stays dim until the fix is done. Cancel and Back are house secondary push buttons with no key; ⎋ is `formEscapeKey`'s.
struct StepFooter<Notices: View>: View {
    let step: Int
    let count: Int
    let createLabel: String
    let creating: Bool
    let canAdvance: Bool
    let whyNot: String?
    let closeList: () -> Bool
    let cancel: () -> Void
    /// ⎋ once no list is open: Cancel's, unless the form says otherwise.
    let escape: () -> Void
    let back: () -> Void
    let advance: () -> Void
    let fix: FooterFix?
    let canFix: Bool
    let runFix: (FooterFix) -> Void
    let notices: Notices

    init(step: Int, count: Int, createLabel: String, creating: Bool, canAdvance: Bool, whyNot: String? = nil, fix: FooterFix? = nil,
         canFix: Bool = true, runFix: @escaping (FooterFix) -> Void = { _ in }, closeList: @escaping () -> Bool,
         cancel: @escaping () -> Void, escape: (() -> Void)? = nil, back: @escaping () -> Void, advance: @escaping () -> Void,
         @ViewBuilder notices: () -> Notices) {
        self.step = step; self.count = count; self.createLabel = createLabel; self.creating = creating
        self.canAdvance = canAdvance; self.whyNot = whyNot; self.fix = fix; self.canFix = canFix; self.runFix = runFix; self.closeList = closeList
        self.cancel = cancel; self.escape = escape ?? cancel; self.back = back; self.advance = advance
        self.notices = notices()
    }

    var body: some View {
        Group(subviews: Group {
            if !canAdvance, !creating, let whyNot { HelpText(whyNot, tone: .warning).environment(\.helpStyle, Typography.caption) }
            notices
        }) { said in
            VStack(alignment: .leading, spacing: Space.gap) {
                said
                actions
            }
            .padding(.top, said.isEmpty ? Space.block : Space.gap).padding(.bottom, Space.block)
        }
    }

    private var actions: some View {
        HStack(spacing: Space.base) {
            Button("Cancel", action: cancel).disabled(creating)
            if let fix {
                Button(fix.title) { runFix(fix) }.help(fix.help).disabled(!canFix || !fix.isReady)
            }
            Spacer(minLength: Space.base)
            if step > 1 { Button("Back", action: back).disabled(creating) }
            PrimaryButton(title: step < count ? "Continue" : createLabel, enabled: canAdvance && !(step == count && fix != nil), action: advance)
        }
        .buttonStyle(.push(.secondary))
        .formEscapeKey(closeList: closeList, cancel: escape)
    }
}
