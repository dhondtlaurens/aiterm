import SwiftUI
import AiTermUI
import AiTermCore

/// The one way an agent, its model and its reasoning are chosen: a tile per agent offered, the models as a list, the
/// reasoning as segments. In the open it is the Agent step's rows; everywhere else it opens from `AgentField`. What a choice means, which agents are offered and
/// whether a missing model can be saved stay with whoever shows it.
struct AgentPicker: View {
    /// The agents offered, in order; none draws no tiles, for a picker whose agent is given.
    let agents: [AgentKind]
    let agent: AgentKind?
    let models: [AgentModel]
    /// The picked model's id, also when it is no longer offered.
    let model: String
    @Binding var reasoning: String?
    /// The catalogue has not been read, or could not be: a model that is not in it is not yet known to be gone.
    var unverified = false
    /// Whether a saved level the picked model does not list is offered all the same, first.
    var keepsReasoning = false
    /// Said in the model list's place when there is nothing to list.
    var noModels = ""
    /// Said under the models: why the catalogue could not be read, or that the picked model is gone.
    var warning: String?
    let selectAgent: (AgentKind) -> Void
    let selectModel: (AgentModel) -> Void
    @State private var older = OlderModels()

    static let unavailableHelp = "A model marked Unavailable is no longer offered. Choose a current one."
    /// Names every CLI and where Settings installs them when none can run.
    static let noAgentNote = AgentKind.allCases.map(\.displayName).sentenceList
        + " aren’t installed. Install them in Settings › Agents."

    /// A catalogue that could not be read says why — "PI couldn’t be launched." — rather than
    /// suggesting a sign-in that would not help.
    static func modelPlaceholder(agent: AgentKind, catalogueLoaded: Bool, failure: String? = nil) -> String {
        catalogueLoaded ? failure ?? agent.harness.noModelsExplanation : "Loading models…"
    }

    var selectedModel: AgentModel? { models.first { $0.id == model } }

    /// The models, led by the picked one when it is not among them.
    var modelChoices: [AgentModel] {
        guard selectedModel == nil, !model.isEmpty else { return models }
        return [AgentModel(id: model, label: unverified ? model : "Unavailable: \(model)", detail: nil,
                           efforts: unverified ? reasoning.map { [$0] } ?? [] : [], defaultEffort: nil)] + models
    }

    /// The reasoning levels of the picked model, and the one in force.
    var efforts: [String] {
        let offered = modelChoices.first { $0.id == model }?.efforts ?? []
        if unverified || (keepsReasoning && selectedModel != nil), let reasoning, !offered.contains(reasoning) { return [reasoning] + offered }
        return offered
    }
    var effort: String? {
        let offered = efforts
        return reasoning.flatMap { offered.contains($0) ? $0 : nil } ?? selectedModel?.defaultEffort ?? offered.first
    }

    /// The agent a field names beside the model: none where the agent is given.
    var shownAgent: AgentKind? { agents.isEmpty ? nil : agent }

    /// The model and its reasoning in one line: "Opus 5.5 · High".
    var choice: String {
        guard let model = modelChoices.first(where: { $0.id == model })?.label else { return noModels }
        return [model, effort?.capitalized].compactMap { $0 }.joined(separator: " · ")
    }

    /// What VoiceOver reads of a field that says the choice.
    var spoken: String {
        [shownAgent?.displayName, choice.replacingOccurrences(of: " · ", with: ", ")].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        FormCard {
            if !agents.isEmpty {
                FormRow("Agent") { tiles() }
            }
            if agents.isEmpty, agent == nil {
                HelpText(Self.noAgentNote, tone: .warning).environment(\.helpStyle, Typography.caption)
            } else {
                modelRow(older: $older)
                reasoningRow
            }
        }
    }

    /// `takesFocus`: whether it has the keyboard as it appears.
    func tiles(takesFocus: Bool = false) -> some View {
        AgentTiles(agents: agents, agent: agent, takesFocus: takesFocus, select: selectAgent)
    }

    /// `older` is kept by whoever shows the row: a list that opens from a field is drawn anew when it no longer fits.
    func modelRow(takesFocus: Bool = false, older: Binding<OlderModels>) -> some View {
        FormRow("Model") {
            if modelChoices.isEmpty { HelpText(noModels).frame(minHeight: Size.control) }
            else { ModelList(models: modelChoices, model: model, takesFocus: takesFocus, older: older) { picked in
                // One no longer offered is shown, not picked.
                if models.contains(picked) { selectModel(picked) }
            } }
            if let warning { HelpText(warning, tone: .warning) }
        }
    }

    @ViewBuilder var reasoningRow: some View {
        if let effort {
            FormRow("Reasoning") {
                SegmentedControl(values: efforts, selection: Binding(get: { effort }, set: { reasoning = $0 }), fits: true) { level, _ in
                    Text(level.capitalized)
                }
            }
        }
    }
}

extension AgentPicker {
    /// The Agent step of New Task. The agent and the model are read here and changed only through `selectAgent` and
    /// `setModel`, which keep the draft's dependent fields in step.
    init<Kind>(model: CreationModel<Kind>) {
        let picked = model.models.contains { $0.id == model.draft.model } ? model.draft.model : model.unavailableModel ?? ""
        let available = model.availableAgents, listed = !model.models.isEmpty || !picked.isEmpty
        let gone = model.catalogueLoaded && !picked.isEmpty && !model.models.contains { $0.id == picked }
        self.init(agents: AgentKind.allCases.filter(available.contains), agent: available.isEmpty ? nil : model.draft.agent,
                  models: model.models, model: picked,
                  reasoning: Binding(get: { model.draft.reasoning }, set: { model.draft.reasoning = $0 }),
                  unverified: !model.catalogueLoaded || model.catalogueFailure != nil,
                  noModels: Self.modelPlaceholder(agent: model.draft.agent, catalogueLoaded: model.catalogueLoaded, failure: model.catalogueFailure),
                  warning: listed ? model.catalogueFailure ?? (gone ? Self.unavailableHelp : nil) : nil,
                  selectAgent: { model.selectAgent($0) },
                  selectModel: { model.draft.setModel($0.id, catalog: model.models) })
    }
}

/// A tile per agent, one control to the keyboard: ← → move the choice.
private struct AgentTiles: View {
    let agents: [AgentKind]
    let agent: AgentKind?
    let takesFocus: Bool
    let select: (AgentKind) -> Void
    @Environment(\.formColumnWidth) private var column
    @Environment(\.surface) private var surface
    @FocusState private var focused: Bool

    var body: some View {
        // All in a line, or two by two.
        let inLine = agents.count < 4 || column >= Pane.fourTiles
        let columns = Array(repeating: GridItem(.flexible(), spacing: Space.base), count: inLine ? max(agents.count, 1) : 2)
        LazyVGrid(columns: columns, spacing: Space.base) {
            ForEach(agents, id: \.self) { kind in
                let on = kind == agent
                Button { select(kind) } label: {
                    HStack(spacing: Space.inset) {
                        VendorMark(agent: kind.session, size: Size.control)
                        Text(kind.displayName).font(Typography.bodyEmphasis).foregroundStyle(on ? Palette.text : Palette.muted).lineLimit(1)
                    }
                    .padding(.horizontal, Space.gap)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: Size.row)
                    .background(RoundedRectangle(cornerRadius: Radius.group).fill(on ? Palette.controlActive : surface.wellFill))
                    .overlay(RoundedRectangle(cornerRadius: Radius.group).strokeBorder(on ? Palette.muted : Palette.border, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusRing(focused && on, cornerRadius: Radius.group)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .picksWithArrows(from: agent, in: agents, focused: $focused, select: select)
        .onAppear { if takesFocus { focused = true } }
        .accessibilityLabel("Agent")
    }
}

/// Whether the older models are unfolded, and whether that was ever asked for: the keyboard is in the list then.
struct OlderModels: Equatable {
    private(set) var isOpen = false, wasAsked = false
    mutating func toggle() { isOpen.toggle(); wasAsked = true }
}

/// The models a list shows, with the older ones behind a row that counts them: folded, only a chosen one of them is in
/// sight, over that row, so the choice never hides.
struct ModelFold: Equatable {
    let shown: [AgentModel]
    /// Where the row that folds them stands among `shown`; nil when there is nothing to fold.
    let row: Int?
    let count: Int

    init(_ models: [AgentModel], chosen: String, isOpen: Bool) {
        let current = models.filter { !$0.isOlder }, older = models.filter(\.isOlder)
        count = older.count
        // With only older ones there is nothing to put them behind.
        guard !current.isEmpty, !older.isEmpty else { shown = models; row = nil; return }
        let kept = isOpen ? [] : older.filter { $0.id == chosen }
        shown = current + (isOpen ? older : kept)
        row = current.count + kept.count
    }

    var title: String { "\(count) older \(count == 1 ? "model" : "models")" }
}

/// The models as a list: every current one in view, with what it is for, and the older ones behind a row (`ModelFold`).
/// One control to the keyboard: ↑ ↓ move the choice through what is in view, and Space opens or folds the older ones.
private struct ModelList: View {
    let models: [AgentModel]
    let model: String
    let takesFocus: Bool
    @Binding var older: OlderModels
    let select: (AgentModel) -> Void
    @Environment(\.fieldListRows) private var leastInView
    @Environment(\.formScroll) private var formScroll
    @Environment(\.surface) private var surface
    @FocusState private var focused: Bool
    /// A model's name before its description, enough for the vendors' own names; a longer one takes what it needs.
    private static let nameWidth: CGFloat = 130
    private static let dot: CGFloat = 14
    /// The picked dot's ring, as thick as it leaves a small hole in the middle.
    private static let dotRing: CGFloat = 4

    private var fold: ModelFold { ModelFold(models, chosen: model, isOpen: older.isOpen) }
    private var lines: Int { fold.shown.count + (fold.row == nil ? 0 : 1) }

    var body: some View {
        Group {
            if let leastInView, lines > leastInView {
                let least = CGFloat(leastInView) * Size.control, all = CGFloat(lines) * Size.control
                ScrollViewReader { reader in
                    ScrollView { rows }
                        .frame(minHeight: least, idealHeight: least, maxHeight: all)
                        .onAppear { reader.scrollTo(model) }
                        .onChange(of: model) { _, picked in reader.scrollTo(picked) }
                }
            } else {
                // Every row in view, so the form is what scrolls: it follows the keyboard.
                rows.onChange(of: model) { _, picked in if focused { formScroll?.scrollTo(picked) } }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.group))
        .groupChrome(fill: surface.wellFill)
        .focusRing(focused, cornerRadius: Radius.group)
        .picksWithArrows(from: models.first { $0.id == model }?.id, in: fold.shown.map(\.id), focused: $focused) { id in
            if let item = models.first(where: { $0.id == id }) { select(item) }
        }
        .onKeyPress(.space) {
            guard fold.row != nil else { return .ignored }
            older.toggle()
            return .handled
        }
        .onAppear { if takesFocus { focused = true } }
        .accessibilityLabel("Model")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(fold.shown.enumerated()), id: \.element.id) { index, item in
                let on = item.id == model
                if index == fold.row { foldRow }
                // Also the one it is on: a default only shown becomes the person's own once they pick it.
                Button { select(item) } label: {
                    HStack(spacing: Space.inset) {
                        Circle().strokeBorder(on ? Palette.text : Palette.tertiary, lineWidth: on ? Self.dotRing : 1)
                            .frame(width: Self.dot, height: Self.dot)
                        Text(item.label).font(Typography.body).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                            .frame(minWidth: Self.nameWidth, alignment: .leading).layoutPriority(1)
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail).font(Typography.caption).foregroundStyle(Palette.muted).lineLimit(1).help(detail)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Space.gap).frame(height: Size.control)
                    .background(on ? Palette.selected : .clear)
                    .overlay(alignment: .top) { if index > 0 { Hairline() } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            if fold.row == fold.shown.count { foldRow }
        }
    }

    private var foldRow: some View {
        Button { older.toggle() } label: {
            HStack(spacing: Space.inset) {
                Icon(.symbol("chevron.right"), size: Size.trailingGlyph).rotationEffect(.degrees(older.isOpen ? 90 : 0)).frame(width: Self.dot)
                Text(fold.title).font(Typography.body)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, Space.gap).frame(height: Size.control)
            .overlay(alignment: .top) { Hairline() }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(older.isOpen ? "Expanded" : "Collapsed")
    }
}

private extension View {
    /// One stop for the keyboard, as `SegmentedControl` is: the arrows move the choice and stop at the ends; with
    /// nothing chosen yet they start at the first.
    func picksWithArrows<Value: Hashable>(from value: Value?, in values: [Value], focused: FocusState<Bool>.Binding,
                                          select: @escaping (Value) -> Void) -> some View {
        focusable().focused(focused).focusEffectDisabled()
            .onMoveCommand { direction in
                let delta = direction == .left || direction == .up ? -1 : 1
                guard let value, values.contains(value) else { if let first = values.first { select(first) }; return }
                if let next = SelectionStep.next(from: value, by: delta, in: values, isSelectable: { _ in true }) { select(next) }
            }
            .accessibilityElement(children: .contain)
    }
}
