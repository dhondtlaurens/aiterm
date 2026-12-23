import SwiftUI
import AiTermCore
import AiTermUI

/// A Start or Done trigger. Each opens with its two-way row, Starts on (An item · A schedule) or Done when (A query
/// matches · The Operator decides, or You decide on a project signal). An item's or a query's trigger is the source it
/// reads, the person's description with its Write button on the label's row, and the query that runs, in short mono
/// editors; a schedule's is the description, its cron, its project and its next runs; the Operator's Done is an optional
/// description of done, You decide a line of help. ⇥ in an empty Describe it or query editor writes its example in.
/// The help under a query names the syntax, says Claude wrote it, or, in warning ink, why the write failed or why
/// AiTerm refuses it.
struct SignalTriggerStep: View {
    @Bindable var model: SignalModel
    let start: Bool
    var body: some View {
        if start {
            FormCard(grouped: true) {
                FormRow("Starts on") {
                    SegmentedControl(values: [SignalModel.StartKind.item, .schedule], selection: $model.startKind) { kind, _ in
                        Text(kind == .item ? "An item" : "A schedule")
                    }
                }
                if model.isScheduled { scheduleProject } else { sourceRow($model.start) }
            }
            FormCard(grouped: true) { queryFields($model.start) }
        } else {
            FormCard(grouped: true) { FormRow("Done when") {
                SegmentedControl(values: model.doneKinds, selection: $model.doneKind) { kind, _ in
                    Text(Self.doneLabel(kind))
                }
                if model.doneKind == .youDecide { HelpText(youDecideHelp) }
                if model.offersMerge {
                    CheckRow("Merge it when it’s ready", isOn: $model.mergeWhenReady,
                             help: "AiTerm merges through the host once it’s approved, its checks pass and its threads are resolved, unless the Oracle vetoes. Offered when the merge request is yours.")
                }
            } }
            switch model.doneKind {
            case .operatorDecides: FormCard(grouped: true) { operatorFields }
            case .youDecide: EmptyView()
            case .query: FormCard(grouped: true) { sourceRow($model.done); queryFields($model.done) }
            }
        }
    }
    /// What a query reads.
    private func sourceRow(_ trigger: Binding<SignalTrigger>) -> some View {
        // A run has no ticket, so a scheduled signal's Done cannot read Jira.
        let jiraOff = !start && model.isScheduled
        return FormRow("Reads") {
            SegmentedControl(values: SignalTrigger.Source.itemSources, selection: trigger.source,
                             isSelectable: { !(jiraOff && $0 == .jira) },
                             help: { jiraOff && $0 == .jira ? "A run has no ticket for a Jira query to match." : nil }) { source, _ in
                HStack(spacing: Space.snug) { Icon(source.mark, size: Size.pickerRowLogo); Text(source.label) }
            }
        }
    }
    /// What runs it: the person's words and the query written from them, a rule between the two.
    private func queryFields(_ trigger: Binding<SignalTrigger>) -> some View {
        let source = trigger.wrappedValue.source
        return VStack(alignment: .leading, spacing: 0) {
            describeField(trigger, source: source).padding(.bottom, Space.gap)
            Hairline()
            queryField(trigger, source: source, label: source == .schedule ? "Cron" : Self.queryLabel(source)).padding(.top, Space.inset)
        }
    }
    private var scheduleProject: some View {
        FormRow("Project") {
            Select(values: [nil] + model.projects.map(\.id), selection: $model.start.project,
                   label: { id in id.flatMap { id in model.projects.first { $0.id == id }?.name } ?? "Choose a project" },
                   isSelectable: { $0 != nil })
            if model.scheduleProjectIsGone { HelpText("Its project was removed. Choose another.", tone: .warning) }
            else { HelpText("Each run starts a task here, on a branch of its own.") }
        }
    }
    /// You decide reads nothing; a schedule waits for the last run's task (O3).
    private var youDecideHelp: String {
        "AiTerm reads no query: its task is done when you say so. A merged or closed merge request still ends it."
            + (model.isScheduled ? " A run is skipped until the last run’s task is archived." : "")
    }
    @ViewBuilder private var operatorFields: some View {
        HeadedField("What done looks like (optional)") {
            PromptField(text: $model.done.description, agent: .operatorAgent, completions: model.doneDescribeCompletions,
                        placeholder: Self.describePlaceholder(.operator, start: false), height: Sheet.queryEditorHeight)
            HelpText("When the worker ends its turn, the Operator judges whether the work is done and the Oracle has to agree. "
                     + "If they disagree, or the Oracle is off, you decide in the Operator’s chat. Left empty: the prompt’s work is complete.")
        }
    }
    private func describeField(_ trigger: Binding<SignalTrigger>, source: SignalTrigger.Source) -> some View {
        HeadedField("Describe it") {
            writeButton(source)
        } content: {
            PromptField(text: trigger.description, agent: .operatorAgent,
                        completions: start ? model.startDescribeCompletions : model.doneDescribeCompletions,
                        placeholder: Self.describePlaceholder(source, start: start), height: Sheet.queryEditorHeight, tabFillsPlaceholder: true)
        }
    }
    private func queryField(_ trigger: Binding<SignalTrigger>, source: SignalTrigger.Source, label: String) -> some View {
        let help = queryHelp(source)
        return HeadedField(label) {
            PromptField(text: trigger.query, agent: .operatorAgent, completions: start ? model.startCompletions : model.doneCompletions,
                        placeholder: Self.queryPlaceholder(source, start: start), height: Sheet.queryEditorHeight, focusOnAppear: false,
                        tabFillsPlaceholder: true)
            HelpText(help.text, tone: help.tone)
        }
    }
    private func writeButton(_ source: SignalTrigger.Source) -> some View {
        let busy = model.writing(start: start).busy
        return Button { Task { await model.write(start: start) } } label: {
            HStack(spacing: Space.snug) {
                if busy { StatusMark(status: .working, size: Size.statusMark) }
                Text(busy ? "Writing…" : "Write " + Self.queryLabel(source))
            }
        }
        .buttonStyle(.push(.secondary)).controlSize(.small)
        .disabled(!model.canWrite(start: start))
    }
    private func queryHelp(_ source: SignalTrigger.Source) -> (text: String, tone: HelpText.Tone) {
        let writing = model.writing(start: start)
        if let error = writing.error { return (error, .warning) }
        if let refusal = start ? model.startRefusal : model.doneRefusal { return (refusal.message, .warning) }
        if writing.written, let checker = Self.checker(source) {
            return ("Written by \(model.queryWriterAgent.harness.shortName) from your description and checked by \(checker). Edit it as you like.", .secondary)
        }
        if !start, model.isScheduled, source == .gitLab || source == .gitHub {
            return ("Checked against the merge request its run opens. A run without one isn’t done.", .secondary)
        }
        return (Self.syntaxHelp(source, start: start, writer: model.queryWriterAgent), .secondary)
    }
    static func doneLabel(_ kind: SignalModel.DoneKind) -> String {
        switch kind { case .query: "A query matches"; case .operatorDecides: "The Operator decides"; case .youDecide: "You decide" }
    }
    static func queryLabel(_ source: SignalTrigger.Source) -> String {
        switch source { case .jira: "JQL"; case .gitLab: "GitLab query"; case .gitHub: "GitHub query"; case .schedule: "cron"; case .operator, .person: "Query" }
    }
    /// Who checked a written query: Jira its JQL, AiTerm GitLab's syntax, GitHub its own.
    private static func checker(_ source: SignalTrigger.Source) -> String? {
        switch source { case .jira: "Jira"; case .gitLab, .schedule: "AiTerm"; case .gitHub: "GitHub"; case .operator, .person: nil }
    }
    private static func describePlaceholder(_ source: SignalTrigger.Source, start: Bool) -> String {
        switch (source, start) {
        case (.jira, true): "My tickets in my open sprints that nobody started yet"
        case (.jira, false): "When it’s handed to someone else"
        case (.gitLab, true): "Merge requests where I’m a reviewer and haven’t reviewed yet, no drafts"
        case (.gitLab, false): "When I’ve approved it"
        case (.gitHub, true): "Pull requests where my review is requested, no drafts"
        case (.gitHub, false): "When I’ve reviewed it"
        case (.schedule, _): "Every Monday at 9am"
        case (.operator, _): "What done looks like, for the Operator and the Oracle"
        case (.person, _): ""
        }
    }
    private static func queryPlaceholder(_ source: SignalTrigger.Source, start: Bool) -> String {
        switch (source, start) {
        case (.jira, true): "assignee = currentUser() AND sprint in openSprints()"
        case (.jira, false): "status = Done"
        case (.gitLab, true): "reviewer:@me review-state:unreviewed draft:no"
        case (.gitLab, false): "reviewer:@me review-state:approved"
        case (.gitHub, true): "is:open user-review-requested:@me"
        case (.gitHub, false): "-user-review-requested:@me"
        case (.schedule, _): "0 9 * * 1"
        case (.operator, _), (.person, _): ""
        }
    }
    private static func syntaxHelp(_ source: SignalTrigger.Source, start: Bool, writer: AgentKind) -> String {
        switch (source, start) {
        case (.jira, true): "Your JQL as written, in the Jira projects you can see. AiTerm checks every minute."
        case (.gitLab, true): "GitLab’s search syntax, naming you in one role: author:@me, assignee:@me or reviewer:@me. AiTerm checks every minute."
        case (.gitHub, true): "GitHub’s search syntax, for pull requests. AiTerm checks every minute."
        case (.jira, false): "Checked against each task’s own ticket: for a merge request, the key in its branch or title."
        case (.gitLab, false), (.gitHub, false): "Checked against each task’s own merge request. A task without one isn’t done."
        case (.schedule, _): "Minute, hour, day of month, month, weekday. Type your own, or describe it and let \(writer.harness.shortName) write it."
        case (.operator, _): "Left empty: the prompt’s work is complete."
        case (.person, _): "No query: you decide when it’s done."
        }
    }
}

extension SignalTrigger.Source {
    /// Its mark on the stack of a signal's pane.
    var stackMark: StackMark {
        switch self {
        case .jira: .brand(Palette.jira)
        case .gitLab: .brand(Palette.gitlab)
        case .gitHub: .brand(Palette.github)
        case .schedule: .sign(.clock)
        case .operator, .person: .sign(.done)
        }
    }
    var label: String {
        switch self { case .jira: "Jira"; case .gitLab: "GitLab"; case .gitHub: "GitHub"; case .schedule: "Schedule"; case .operator: "Operator"; case .person: "You decide" }
    }
    var mark: IconSource {
        switch self {
        case .jira: .brand(Palette.jira)
        case .gitLab: .brand(Palette.gitlab)
        case .gitHub: .brand(Palette.github)
        case .schedule: .symbol("clock")
        case .operator: .symbol("checkmark.seal")
        case .person: .symbol("person")
        }
    }
}

/// A schedule's next four runs, each with its project, and how the schedule keeps time.
struct SignalNextRuns: View {
    let model: SignalModel
    var body: some View {
        PaneFacts(title: "Next runs", items: model.nextRuns) { run in
            HStack(spacing: Space.base) {
                Text(Self.time(run, calendar: model.calendar)).font(Typography.caption.tabular).foregroundStyle(Palette.text)
                Spacer(minLength: Space.snug)
                if let project = model.scheduleProject {
                    Text(project.name).font(Typography.help).foregroundStyle(Palette.muted).lineLimit(1)
                }
            }
        } note: {
            HelpText(model.nextRuns.isEmpty ? "Enter a schedule to see its runs." : "In your Mac’s time zone, \(model.calendar.timeZone.identifier). Nothing starts when you \(model.isEditing ? "save" : "create") it. "
                     + "A run missed while AiTerm was closed or asleep starts once when it’s back; older misses are dropped.")
        }
    }
    /// `Mon 30 Nov 09:00`.
    static func time(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB"); formatter.calendar = Cron.gregorian(calendar); formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE d MMM HH:mm"
        return formatter.string(from: date)
    }
}

/// What the Start query finds now, each item with the project it would start in, and how many would start.
struct SignalMatchPreview: View {
    let model: SignalModel
    /// The most items it lists; the count says how many start in all.
    private static let limit = 20
    var body: some View {
        // Nothing starts: the heading says so, and a count of none with it would say it twice.
        let none = model.startCount == 0 && !model.isSwitchedOff && !model.previewing && model.previewError == nil
        PaneFacts(title: none ? "No items start now." : title, count: none ? nil : model.startCount,
                  items: Array(model.previewItems.prefix(Self.limit))) { preview($0) } note: {
            if model.previewItems.count > Self.limit { HelpText("And \(model.previewItems.count - Self.limit) more.") }
            if model.previewing { HelpText("Checking matches…") }
            else if let error = model.previewError { HelpText(error, tone: .warning) }
            else if model.isSwitchedOff { HelpText(SignalModel.switchedOffHelp) }
            else if none { HelpText("The signal watches for future matches.") }
            else if model.startCount != nil { HelpText("Existing tasks, including ones you made, continue with this prompt after their turn.") }
            else { HelpText("Enter a query to check matches.") }
        }
    }
    private var title: String {
        model.isSwitchedOff ? "Matches now" : model.isEditing ? "Starts when you save it" : "Starts when you create it"
    }
    private func preview(_ item: SignalItem) -> some View {
        let projects = ItemProjectMapper.projects(for: item.item, in: model.projects)
        let refusal = model.refusal(of: item)
        return VStack(alignment: .leading, spacing: Space.hairline) {
            HStack(alignment: .firstTextBaseline, spacing: Space.base) {
                Text(key(item.item)).font(Typography.caption.tabular).foregroundStyle(Palette.link).fixedSize()
                Text(item.title).font(Typography.caption).foregroundStyle(Palette.text).lineLimit(1).help(item.title)
                Spacer(minLength: 0)
                if refusal == nil {
                    Text(projects.map(\.name).sentenceList).font(Typography.help).foregroundStyle(Palette.muted).lineLimit(1).layoutPriority(1)
                }
            }
            if let refusal {
                HelpText(refusal, tone: .warning, fixedVerticalSize: false).environment(\.helpStyle, Typography.help)
            }
        }
    }
    private func key(_ item: ItemRef) -> String {
        switch item {
        case .ticket(let ticket): ticket.key
        case .mergeRequest(let request): (model.start.source == .gitHub ? "#" : "!") + String(request.number)
        case .run: "Item"
        }
    }
}
