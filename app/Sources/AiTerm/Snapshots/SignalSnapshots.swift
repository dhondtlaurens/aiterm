#if DEBUG
import SwiftUI
import AiTermCore
import AiTermUI

@MainActor enum SignalSnapshots {
    /// The form on `step`, in a pane window `width` across; `picking` opens that agent's picker.
    private static func drawn(_ model: SignalModel, step: Int, width: CGFloat = 1080, picking: Int? = nil) -> some View {
        SignalSheet(model: model).seeded(step: step, picking: picking).frame(width: width, height: 860)
    }
    /// Each step at the widest and the narrowest arrangement, and an agent's picker open from its field.
    static var widths: [Snapshot] {
        [1536, 608].flatMap { width in
            SignalModel.stepNames.indices.map { step in
                Snapshot("pane-signal-\(width)-\(step + 1).png", hostedOnly: true) { drawn(model(.jira), step: step + 1, width: CGFloat(width)) }
            } + [Snapshot("pane-signal-\(width)-picker.png", hostedOnly: true) {
                drawn(model(.jira), step: SignalModel.agentsStep, width: CGFloat(width), picking: 0)
            }]
        }
    }
    static var all: [Snapshot] {
        var values: [Snapshot] = []
        for source in [SignalTrigger.Source.jira, .gitLab] {
            for step in SignalModel.stepNames.indices.map({ $0 + 1 }) {
                values.append(Snapshot("signal-\(source.rawValue)-\(step).png") { drawn(model(source), step: step) })
            }
        }
        values += [
            Snapshot("signal-agy-offline.png") {
                let failure = ModelListError.failed(.agy, 1, "Sign in to read your models.")
                var check = HarnessCheck(.models, passed: false, explanation: failure.summary)
                check.modelListFailure = failure
                let card = HarnessSnapshot.reduce(agent: .agy, cliAvailable: true, integrationState: .current, models: [], checks: [check])
                let context = SignalContext(installed: { [.agy] }, harness: .preview(snapshots: [.agy: card]))
                let signal = Signal(name: "Review fixes", createdAt: Snapshots.clock.now, start: .init(source: .gitLab, query: "reviewer:@me"),
                    done: .init(source: .operator, query: ""), work: .init(prompt: "Review the change."),
                    agents: [.init(agent: .agy, model: "gemini-4-neon", reasoning: "high")], finish: .init(then: .keep))
                return drawn(SignalModel(signal: signal, projects: [], context: context, save: { _ in }), step: SignalModel.agentsStep)
            },
            // A Start query that names no role of the account's is refused under its field.
            Snapshot("signal-gitLab-refused.png") {
                let model = model(.gitLab); model.start.query = "review-state:unreviewed draft:no"
                return drawn(model, step: SignalModel.startStep)
            },
            // The account's own merge requests: merge when ready is offered, and on.
            Snapshot("signal-gitLab-merge.png") {
                let model = model(.gitLab); model.name = "My merge requests"
                model.start = SignalTrigger(source: .gitLab, description: "My merge requests with a thread waiting on my reply",
                                            query: "author:@me threads:waiting-on-me")
                model.done = SignalTrigger(source: .gitLab, description: "When no thread waits on my reply", query: "-threads:waiting-on-me")
                model.mergeWhenReady = true; model.then = .keep
                return drawn(model, step: SignalModel.doneStep)
            },
            // Claude writing the Start query: the button is its own progress, the fields stay editable.
            Snapshot("signal-jira-writing.png") { writing(.jira) },
            Snapshot("signal-gitLab-writing.png") { writing(.gitLab) },
        ]
        return values
    }
    /// A schedule's and the Operator Done's sheets, as the 1B/2B proposal draws them; drawn last so no earlier image
    /// moves.
    static var scheduled: [Snapshot] {
        var values: [Snapshot] = []
        for step in SignalModel.stepNames.indices.map({ $0 + 1 }) {
            values.append(Snapshot("signal-schedule-\(step).png") { drawn(scheduleModel(), step: step) })
        }
        values += [
            // Claude writing the cron: until one is written, its help names the five fields.
            Snapshot("signal-schedule-writing.png") {
                let model = scheduleModel(); model.start.description = "Weekdays at half past eight, not on Fridays"
                model.start.query = "30 8 * * 1-4"; model.seed(writing: QueryWriting(busy: true), start: true)
                return drawn(model, step: SignalModel.startStep)
            },
            // A cron AiTerm refuses says why; Continue waits for a valid cron and a project.
            Snapshot("signal-schedule-refused.png") {
                let model = scheduleModel(); model.start.query = "0 9 * * Mo"; model.start.project = nil
                return drawn(model, step: SignalModel.startStep)
            },
            // A query Done on a scheduled signal: checked against its run's merge request, Jira off, merge offered.
            Snapshot("signal-schedule-query-done.png") {
                let model = scheduleModel(); model.doneKind = .query
                model.done = SignalTrigger(source: .gitLab, description: "When it’s merged", query: "state:merged")
                model.seed(writing: QueryWriting(written: true), start: false)
                model.mergeWhenReady = true; model.then = .remove; model.deleteMergedBranch = true
                return drawn(model, step: SignalModel.doneStep)
            },
            // The Operator decides on a Jira signal, its description left empty.
            Snapshot("signal-jira-operator-done.png") {
                let model = model(.jira); model.doneKind = .operatorDecides; model.done.description = ""; model.then = .keep
                return drawn(model, step: SignalModel.doneStep)
            },
        ]
        return values
    }
    /// A project signal's sheets: a GitLab review signal at each step, a weekly schedule's Done when on You decide, and
    /// the review signal's Done when on You decide, removing its task with its merged branch. Drawn after every other
    /// signal image so none of those moves.
    static var project: [Snapshot] {
        var values: [Snapshot] = []
        for step in SignalModel.stepNames.indices.map({ $0 + 1 }) {
            values.append(Snapshot("signal-project-gitLab-\(step).png") {
                let model = model(.gitLab, kind: .project); model.then = .archive
                return drawn(model, step: step)
            })
        }
        values.append(Snapshot("signal-project-schedule-5.png") {
            drawn(scheduleModel(kind: .project), step: SignalModel.doneStep)
        })
        values.append(Snapshot("signal-project-remove-done.png") {
            let model = model(.gitLab, kind: .project); model.doneKind = .youDecide; model.then = .remove; model.deleteMergedBranch = true
            return drawn(model, step: SignalModel.doneStep)
        })
        return values
    }
    /// A weekly schedule in the one project, done when the Operator decides (You decide on a project signal), its cron
    /// written by Claude.
    static func scheduleModel(kind: Signal.Kind = .operator) -> SignalModel {
        let model = model(.jira, kind: kind, matched: false)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/Brussels")!
        model.calendar = calendar; model.now = { Snapshots.clock.now }
        model.name = "Weekly dependency update"
        model.startKind = .schedule
        model.start.description = "Every Monday at 9am"; model.start.query = "0 9 * * 1"
        model.done.description = "A merge request is open and its pipeline is green, or nothing needed updating"
        model.prompt = "Update the dependencies that have a minor or patch release, run the tests, then /psg:review."
        model.mergeWhenReady = true; model.then = .archive
        model.seed(writing: QueryWriting(written: true), start: true)
        return model
    }
    /// The Start trigger described, its query not yet written, while Claude writes it.
    private static func writing(_ source: SignalTrigger.Source) -> some View {
        let model = model(source, matched: false); model.start.query = ""
        model.seed(writing: QueryWriting(busy: true), start: true)
        return drawn(model, step: SignalModel.startStep)
    }
    /// A signal of `source` with both triggers described and written by Claude; `matched` with its match preview read.
    static func model(_ source: SignalTrigger.Source, kind: Signal.Kind = .operator, matched: Bool = true) -> SignalModel {
        let jira = JiraProjectRef(id: "pay", key: "PAY", name: "Payments", siteURL: URL(string: "https://jira.example")!)
        let remote = "https://gitlab.example.com/shop/webshop"
        let project = Project(id: UUID(), name: "webshop", path: "/synthetic/webshop", provider: .gitlab,
                              remoteUrl: remote, addedAt: Snapshots.clock.now, collapsed: false, jiraProjects: [jira])
        let read: SignalRead
        if source == .jira {
            let titles = ["Cart drawer keeps focus on close", "Round prices per order, not per line", "Export orders without VAT", "Rotate the staging certificates"]
            read = SignalRead(items: zip(["PAY-142", "PAY-150", "PAY-151", "OPS-12"], titles).map { key, title in
                let ticket = JiraTicket(key: key, summary: title, description: "A synthetic description.", issueType: "Task", status: "To Do",
                                        url: "https://jira.example/browse/" + key)
                return SignalItem(item: .ticket(site: "https://jira.example", key: key), title: title, description: ticket.description, ticket: ticket)
            }, complete: true)
        } else {
            let requests = [(412, "Search facets count hidden products"), (96, "Cache the price list per market")]
            read = SignalRead(items: requests.map { number, title in
                let request = MergeRequest(iid: number, title: title, sourceBranch: "fix/facets", targetBranch: "main", author: "sam",
                                           state: "opened", draft: false, url: remote + "/-/merge_requests/" + String(number),
                                           description: "A synthetic merge request description.")
                return SignalItem(item: .request(remote: remote, number: number), title: title, description: request.description, mergeRequest: request)
            }, complete: true, accountUser: "alex")
        }
        let context = SignalContext(models: models, defaults: [.claude: .init(agent: .claude, model: "claude-opus-5-5", reasoning: "high"),
                                                              .codex: .init(agent: .codex, model: "gpt-6-astra", reasoning: "medium"),
                                                              .agy: .init(agent: .agy, model: "gemini-4-neon", reasoning: "medium")])
        let model = SignalModel(kind: kind, projects: [project], context: context, at: Snapshots.clock.now, preview: { _ in read }, save: { _ in })
        if source == .jira {
            model.name = "Sprint tickets"
            model.start = SignalTrigger(source: .jira, description: "My tickets in my open sprints, labelled ai, that nobody started yet",
                                        query: #"assignee = currentUser() AND sprint in openSprints() AND labels = "ai" AND statusCategory = "To Do""#)
            model.done = SignalTrigger(source: .gitLab, description: "When a reviewer is asked on its merge request", query: "reviewer:any")
            model.prompt = "/psg:plan, then /psg:implement and /psg:review"
        } else {
            model.name = "Reviews"
            model.start = SignalTrigger(source: .gitLab, description: "Merge requests where I’m a reviewer and haven’t reviewed yet, no drafts",
                                        query: "reviewer:@me review-state:unreviewed draft:no")
            model.done = SignalTrigger(source: .gitLab, description: "When I’ve approved it", query: "reviewer:@me review-state:approved")
            model.prompt = "/psg:peer-review"
            for row in model.agentRows where row.choice.agent != .claude { model.removeAgent(row.id) }
        }
        model.seed(writing: QueryWriting(written: true), start: true); model.seed(writing: QueryWriting(written: true), start: false)
        if matched { try! model.received(preview: read) }
        return model
    }
    private static let models: [AgentKind: [AgentModel]] = [
        .claude: [AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "high")],
        .codex: [AgentModel(id: "gpt-6-astra", label: "gpt-6-astra", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "medium")],
        .agy: [AgentModel(id: "gemini-4-neon", label: "Gemini 4 Neon", detail: nil, efforts: ["low", "medium", "high", "xhigh"], defaultEffort: "medium")],
    ]
}
#endif
