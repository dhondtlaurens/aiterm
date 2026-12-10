import Foundation

/// Everything AiTerm knows about one agent's harness that is not its driver's own business: the
/// CLI and how it is installed, how tasks and headless requests launch it, its reasoning levels and where its model
/// list comes from, where its skills live, and the driver that reports its state. One adapter file per
/// agent (`ClaudeHarness.swift`, `CodexHarness.swift`, `AgyHarness.swift`, `PiHarness.swift`), reached
/// through `AgentKind.harness` — the one switch over the agents — so a vendor's change, or a fifth
/// harness, is an edit in one place rather than a hunt through a switch in every file that needs a fact.
public struct Harness: Sendable {
    public let agent: AgentKind
    /// The CLI's name on the login shell's `PATH`.
    public let executable: String
    public let displayName: String
    /// Short vendor caption used in footer resets cards and copy (`"Claude"`, `"Codex"`, `"Antigravity"`, `"PI"`).
    public let shortName: String
    /// Whether this harness has its own vendor row in the usage footer (PI relays Codex's limits rather than having its own).
    public let reportsOwnUsage: Bool
    /// Whether each of its processes reports its own copy of the account's limits, from its last API reply, dated
    /// only on arrival (Claude): a reading is then merged window by window (`Usage.mergingProcessCopy`), as the
    /// daemon's `UsageStore` merges it, so an idle tab's copy cannot move a window back.
    public var usageFromProcessCopies: Bool = false
    /// Whether this harness participates in Operator weekly-usage auto-switching.
    public let participatesInWeeklySwitch: Bool
    /// Where the vendor lets the person manage usage resets, if applicable.
    public let usagePageURL: URL?
    /// Whether this harness's driver installs a status-line usage feed whose health the footer probes.
    public let hasStatusLineFeed: Bool
    /// Filename under AiTerm's Application Support folder holding the person's original status-line command.
    public let statusLineOriginalFilename: String
    /// Checks whether the bundled status-line shim is currently installed in the agent's config.
    let statusLineInstalled: (@Sendable (_ home: URL, _ shimPath: String) -> Bool)?
    /// The harness's configuration directory when it is configurable and shown on Settings › Agents.
    let configDirectory: (@Sendable (_ home: URL) -> URL?)?
    /// Whether `session` has not yet been corroborated by its harness's own status line/hook feed.
    let isUncorroborated: (@Sendable (_ session: SessionInfo) -> Bool)?
    /// Builds the live usage-resets reader for this harness, if it reports resets.
    let makeUsageResetsReader: (@Sendable () -> any UsageResetsReader)?
    /// How far AiTerm supports the agent (`SupportTier`), derived at runtime from `compat/capabilities.json`.
    public var support: SupportTier { CapabilitiesManifest.active.supportTier(for: agent) }
    /// Whether the delivery check drives the CLI, derived at runtime from `compat/capabilities.json`.
    public var messagingChecked: Bool { CapabilitiesManifest.active.messagingChecked(for: agent) }
    /// Whether this harness can host the Operator chat (`launch.operator` in `compat/capabilities.json`).
    public var supportsOperator: Bool { CapabilitiesManifest.active.supportsOperator(for: agent) }
    /// Whether this harness reports usage-limit resets (`usage.resets` in `compat/capabilities.json`).
    public var supportsUsageResets: Bool { CapabilitiesManifest.active.supportsUsageResets(for: agent) }
    /// Whether AiTerm reads worker replies from this harness's transcript (`worker.reply` in `compat/capabilities.json`).
    public var supportsWorkerReply: Bool { CapabilitiesManifest.active.supportsWorkerReply(for: agent) }
    /// Whether this harness reports turn errors (`state.error` in `compat/capabilities.json`).
    public var supportsErrorState: Bool { CapabilitiesManifest.active.supportsErrorState(for: agent) }
    /// The vendor's own installer, which Install runs through the login shell (`CLIInstaller`).
    public let installCommand: String
    /// The reasoning levels offered while no model is picked, and the one picked then.
    let fallbackEfforts: [String]
    let defaultEffort: String
    /// What the harness card and the task sheets say when the agent lists no models: how to get
    /// some, where the CLI has a way.
    public let noModelsExplanation: String
    /// What a picked skill is written with in the prompt; a command is always written with `/`.
    public let skillSigil: Character
    /// CLI arguments for listing installed skills when the harness supports discovery.
    var skillListArguments: [String]? = nil
    /// Standard input sent to the skill-listing CLI when it reads a request on stdin.
    var skillListInput: String? = nil
    /// Per-harness native skill query/parse/merge over on-disk skills, when the CLI adds native skills.
    let nativeSkills: (@Sendable (_ query: NativeSkills.Query, _ disk: [AgentCompletion], _ projectPath: String?, _ home: URL) -> [AgentCompletion])?
    /// Locates the conversation transcript file for `conversation` under `home`, when this harness records one AiTerm reads.
    let transcriptFile: (@Sendable (_ conversation: String, _ home: URL) -> URL?)?
    /// Extracts the assistant reply text from one parsed transcript record, when this harness records transcripts AiTerm reads.
    let parseTranscriptReply: (@Sendable (_ record: JSONValue) -> String?)?
    /// The daemon's path for this agent's events, which a driver's Test posts to.
    let hookEndpoint: String
    /// What the driver installs from the app bundle, when it installs anything from there.
    let bundledResource: BundledResource?
    /// What goes right before a launch prompt, when the CLI takes one only after a flag: Antigravity's
    /// `-i`, without which the prompt lands in its input unsent.
    let promptFlag: [String]
    /// The launch command's arguments after the CLI and before the prompt, unquoted.
    let launchArguments: @Sendable (_ model: String, _ reasoning: String?) -> [String]
    /// The model and reasoning words, unquoted.
    let modelArguments: @Sendable (_ model: String, _ reasoning: String?) -> [String]
    /// A review tab's read-only arguments, when the CLI offers them.
    let readOnlyLaunchArguments: (@Sendable (_ model: String, _ reasoning: String?) -> [String])?
    /// A worker's launch arguments after the CLI when they differ from ordinary/read-only launch arguments.
    let workerArguments: (@Sendable (_ model: String, _ reasoning: String?, _ readOnly: Bool, _ publishing: Bool) -> [String])?
    /// Per-harness files written inside a worker-guard environment (`folder`), returning the harness's hook settings
    /// file when it creates one. When `workerMcp` is provided, also injects the tokenless `/worker` MCP server.
    let workerGuardSetup: (@Sendable (_ folder: URL, _ scopeFile: URL, _ executable: URL, _ workerMcp: WorkerMcpConfig?) throws -> URL?)?
    /// Arguments the worker-guard CLI shim prepends before `"$@"` when wrapping this harness's executable.
    let workerGuardShimArguments: (@Sendable (_ folder: URL, _ workerMcp: WorkerMcpConfig?) -> [String])?
    /// A single read-only answer, with an empty model left to the CLI.
    let readOnlyHeadless: @Sendable (_ prompt: String, _ folder: String, _ readable: [String], _ answerFile: String,
                                   _ model: String, _ reasoning: String?) -> [String]
    let readsAnswerFromFile: Bool
    let headlessAnswer: @Sendable (_ stdout: String, _ answerFile: String?) -> String?
    /// The arguments after the CLI that resume conversation `id` — the one the agent's own hooks name
    /// (`SessionInfo.conversationId`) — as the CLI's `--help` spells them, unquoted.
    let resumeArguments: @Sendable (_ conversation: String) -> [String]
    let models: ModelListing
    /// Where the agent keeps skills and commands, globally and in the project, in the order the
    /// CLI reads them: the first of a name wins.
    let skillRoots: @Sendable (_ home: URL, _ project: URL?) -> [SkillRoot]
    /// The driver, given the private endpoint, client runtime and bundled resource it installs
    /// (`HarnessResources`); `nil` without one it needs.
    let makeDriver: @Sendable (_ home: URL, _ endpoint: HookEndpoint, _ runtime: HookClientRuntime, _ resource: String?) -> (any HarnessDriver)?
    /// Materializes this harness's per-session adapter bundle under `AiTermPaths.sessionsDirectory(home:)`,
    /// or returns `nil` when no per-session injection is needed (e.g. a `.current` global Codex driver
    /// or an un-repaired legacy Pi extension already targeting `endpoint`).
    var prepareSessionBundle: (@Sendable (_ context: SessionBundleContext) throws -> SessionBundle?)? = nil
    /// Why this harness's per-session bundle cannot launch unattended right now, or `nil` when ready.
    var sessionBundleUnreadyReason: (@Sendable (_ home: URL, _ endpoint: HookEndpoint, _ runtime: HookClientRuntime, _ locate: @Sendable (String) -> String?) -> String?)? = nil
    /// Minimum CLI version required for fail-closed Operator support, or `nil` when this harness cannot host the Operator.
    public var operatorMinimumVersion: ReleaseVersion? = nil
    /// Per-generation client files expected under `credentials/<id>/<gen>/` for `OperatorLaunch.needsClientReload`.
    public var operatorExpectedClientFiles: [String] = []
    /// Harness-level shell denial patterns that mirror `ShellGate.hardDenial` as a CLI backstop.
    public var operatorShellDenials: [String] = []
    /// Builds this harness's Operator gate settings payload when it writes one to a file.
    var operatorGateSettings: (@Sendable (_ endpoint: HookEndpoint, _ runtime: HookClientRuntime, _ tokenFile: URL) throws -> String)? = nil
    /// Static CLI launch words for an Operator session (used by contract tests and Claude launch assembly).
    var operatorLaunchWords: (@Sendable (_ model: String, _ reasoning: String?, _ folder: URL, _ resuming: String?, _ clientFolder: URL?) -> [String])? = nil
    /// Prepares profile-level trust / validates login-shell config resolution before acquiring `authority.lock`.
    var prepareOperatorTrust: (@Sendable (_ folder: URL, _ home: URL) throws -> Void)? = nil
    /// Writes per-generation Operator client files under `context.clientFolder` and returns the launch command.
    var prepareOperatorLaunch: (@Sendable (_ context: OperatorLaunchContext) throws -> OperatorLaunchAdapterResult)? = nil
    /// Why this harness's Operator cannot launch unattended right now (e.g. untrusted Operator hook), or `nil` when ready.
    var operatorUnreadyReason: (@Sendable (_ home: URL, _ endpoint: HookEndpoint, _ runtime: HookClientRuntime, _ locate: @Sendable (String) -> String?) -> String?)? = nil

    /// The CLI’s model and reasoning flag spellings, shared by interactive and headless runs.
    func modelArguments(model: String, reasoning: String?) -> [String] {
        modelArguments(model, reasoning)
    }

    /// The launch command's words before its prompt, unquoted (`AgentCommand` quotes them).
    func launchWords(model: String, reasoning: String?) -> [String] {
        [executable] + launchArguments(model, reasoning)
    }

    /// A read-only launch's words before its prompt, when the CLI offers one.
    func readOnlyLaunchWords(model: String, reasoning: String?) -> [String]? {
        readOnlyLaunchArguments.map { [executable] + $0(model, reasoning) }
    }

    /// A worker's launch words before its prompt, unquoted (`AgentCommand` quotes them).
    func workerWords(model: String, reasoning: String?, readOnly: Bool = false, publishing: Bool = false) -> [String] {
        if let workerArguments { return [executable] + workerArguments(model, reasoning, readOnly, publishing) }
        let ordinary = launchWords(model: model, reasoning: reasoning)
        return readOnly ? readOnlyLaunchWords(model: model, reasoning: reasoning) ?? ordinary : ordinary
    }

    /// One read-only headless request, carrying an answer file only when the CLI writes its answer there.
    func readOnlyHeadless(prompt: String, folder: String, readable: [String], answerFile: String,
                          model: String, reasoning: String?) -> HeadlessInvocation {
        HeadlessInvocation(executable: executable,
                           arguments: readOnlyHeadless(prompt, folder, readable, answerFile, model, reasoning),
                           answerFile: readsAnswerFromFile ? answerFile : nil)
    }

    /// The resume command's words, unquoted (`AgentCommand` quotes them): the CLI, the conversation,
    /// then the model and reasoning it was launched with, when those are known.
    func resumeWords(conversation: String, model: String?, reasoning: String?) -> [String] {
        [executable] + resumeArguments(conversation) + (model.map { launchArguments($0, reasoning) } ?? [])
    }

    /// The reasoning levels for the picked model. The CLIs publish them per model now, so the
    /// agent's own list is only the answer when no model is picked, or when the picked model comes
    /// from a source that carries no levels (the aliases, `availableModels`). A model that
    /// publishes *no* levels — Haiku, whose catalogue entry says `thinking: none` — is not that
    /// case: it genuinely takes no reasoning flag, and returning an empty list says so.
    public func efforts(for model: AgentModel?) -> [String] { model?.efforts ?? fallbackEfforts }

    public func defaultEffort(for model: AgentModel?) -> String? {
        guard let model else { return defaultEffort }
        return model.defaultEffort
    }

    /// Whether the bundled status-line shim is installed in `home` for this harness (true when it has no status-line feed).
    public func isStatusLineInstalled(home: URL, shimPath: String) -> Bool {
        statusLineInstalled?(home, shimPath) ?? true
    }

    /// Whether `session` has not yet been corroborated by its harness's own status line/hook feed.
    public func isUncorroborated(_ session: SessionInfo) -> Bool {
        isUncorroborated?(session) ?? false
    }

    /// The harness's configuration directory under `home`, when it has a configurable directory to display or key on.
    public func configDirectory(home: URL) -> URL? {
        configDirectory?(home)
    }

    /// Locates `conversation`'s transcript file under `home`, when this harness records one AiTerm reads.
    public func transcriptFile(conversation: String, home: URL) -> URL? {
        transcriptFile?(conversation, home)
    }

    /// Extracts the assistant reply text from a parsed transcript record, when this harness records transcripts AiTerm reads.
    public func parseTranscriptReply(_ record: JSONValue) -> String? {
        parseTranscriptReply?(record)
    }

    /// Prepares this harness's per-session adapter bundle under `AiTermPaths.sessionsDirectory(home:)`.
    public func prepareSessionBundle(_ context: SessionBundleContext) throws -> SessionBundle? {
        try prepareSessionBundle?(context)
    }

    /// Why this harness's per-session bundle cannot run unattended right now, or `nil` when ready.
    public func sessionBundleUnreadyReason(home: URL, endpoint: HookEndpoint, runtime: HookClientRuntime,
                                           locate: @escaping @Sendable (String) -> String? = { LoginShellLocator.shared.locate($0) }) -> String? {
        sessionBundleUnreadyReason?(home, endpoint, runtime, locate)
    }

    /// Whether `version` meets this harness's minimum version for fail-closed Operator support.
    public func supportsOperatorVersion(_ version: String?) -> Bool {
        guard let minimum = operatorMinimumVersion, let version, let parsed = ReleaseVersion(version) else { return false }
        return parsed >= minimum
    }

    /// Whether this harness implements an Operator launch adapter.
    public var hasOperatorAdapter: Bool { prepareOperatorLaunch != nil }

    /// Static Operator CLI launch words when this harness exposes them.
    public func operatorLaunchWords(model: String, reasoning: String?, folder: URL, resuming: String? = nil,
                                    clientFolder: URL? = nil) -> [String]? {
        operatorLaunchWords?(model, reasoning, folder, resuming, clientFolder)
    }

    /// Validates profile resolution and records any folder trust needed before acquiring `authority.lock`.
    public func prepareOperatorTrust(folder: URL, home: URL) throws {
        try prepareOperatorTrust?(folder, home)
    }

    /// Materializes this harness's per-generation Operator files and returns the command typed in its window.
    public func prepareOperatorLaunch(_ context: OperatorLaunchContext) throws -> OperatorLaunchAdapterResult? {
        try prepareOperatorLaunch?(context)
    }

    /// Builds this harness's Operator gate settings payload when it writes one to a file.
    public func operatorGateSettings(endpoint: HookEndpoint, runtime: HookClientRuntime, tokenFile: URL) throws -> String? {
        try operatorGateSettings?(endpoint, runtime, tokenFile)
    }

    /// Why this harness's Operator cannot run unattended right now, or `nil` when ready.
    public func operatorUnreadyReason(home: URL, endpoint: HookEndpoint, runtime: HookClientRuntime,
                                      locate: @escaping @Sendable (String) -> String? = { LoginShellLocator.shared.locate($0) }) -> String? {
        operatorUnreadyReason?(home, endpoint, runtime, locate)
    }

    /// Environment variables whose login-shell values harnesses inspect (kept inside `Harnesses/`
    /// so `LoginShellLocator` stays agent-neutral).
    public static let loginShellEnvironmentVariables = ["CODEX_HOME"]

    /// The live usage-resets readers for every harness whose manifest reports `usage.resets`.
    public static func defaultUsageResetsReaders() -> [AgentKind: any UsageResetsReader] {
        var readers: [AgentKind: any UsageResetsReader] = [:]
        for agent in AgentKind.allCases where agent.harness.supportsUsageResets {
            if let reader = agent.harness.makeUsageResetsReader?() {
                readers[agent] = reader
            }
        }
        return readers
    }
}

/// Inputs passed to a harness's Operator launch adapter (`Harness.prepareOperatorLaunch`).
public struct OperatorLaunchContext: Sendable {
    public var model: String
    public var reasoning: String?
    public var instructions: String
    public var folder: URL
    public var clientFolder: URL
    public var credentialFile: URL
    public var home: URL
    public var endpoint: HookEndpoint
    public var runtime: HookClientRuntime
    public var resuming: String?
    public var resources: [AgentKind: String]

    public init(model: String, reasoning: String?, instructions: String, folder: URL, clientFolder: URL,
                credentialFile: URL, home: URL, endpoint: HookEndpoint, runtime: HookClientRuntime,
                resuming: String? = nil, resources: [AgentKind: String] = [:]) {
        self.model = model; self.reasoning = reasoning; self.instructions = instructions
        self.folder = folder; self.clientFolder = clientFolder; self.credentialFile = credentialFile
        self.home = home; self.endpoint = endpoint; self.runtime = runtime
        self.resuming = resuming; self.resources = resources
    }
}

/// Runtime and socket endpoint needed to inject the tokenless `/worker` MCP server into an Operator worker.
public struct WorkerMcpConfig: Equatable, Sendable {
    public var endpoint: HookEndpoint
    public var runtime: HookClientRuntime

    public init(endpoint: HookEndpoint, runtime: HookClientRuntime) {
        self.endpoint = endpoint
        self.runtime = runtime
    }

    /// Arguments for `hook_client.py mcp --socket <sock> --route /worker` (tokenless, parent-PID-authenticated).
    public var arguments: [String] {
        runtime.arguments(mode: "mcp", endpoint: endpoint, route: "/worker")
    }
}

/// Output of a harness's Operator launch adapter: the command typed into the Operator's window.
public struct OperatorLaunchAdapterResult: Equatable, Sendable {
    public var command: String
    public init(command: String) { self.command = command }
}

/// How far AiTerm supports an agent, as `docs/configuration.md` tells the person.
///
/// - `basic`: tasks and tabs launch and resume; models, reasoning and skills are offered; the row's
///   state comes from the agent's own hooks or events; the context ring fills; it can be the Oracle;
///   Settings installs, repairs and tests its driver; the compatibility check captures it.
/// - `full`: basic, and the row's state is checked against a tick (needs-input included), AiTerm
///   types into it once the delivery check passed, and the Operator can give it a task as a worker:
///   choose it, guard its branch and read its replies from its transcript.
///
/// Account usage and background work show where an agent reports them; neither is a tier's.
public enum SupportTier: String, Sendable {
    case basic, full
}

public extension AgentKind {
    /// The agents with full support, in `allCases` order: the Operator's workers and the delivery
    /// check's CLIs.
    static var fullSupport: [AgentKind] { allCases.filter { $0.harness.support == .full } }

    /// The agents the delivery check covers, in `allCases` order: every full one, and any on its way.
    static var messagingChecked: [AgentKind] { allCases.filter { $0.harness.messagingChecked } }

    /// The agents that have their own vendor row in the usage footer, in `allCases` order.
    static var usageVendors: [AgentKind] { allCases.filter { $0.harness.reportsOwnUsage } }

    /// The agents that participate in Operator weekly-usage switching, in `allCases` order.
    static var weeklySwitchAgents: [AgentKind] { allCases.filter { $0.harness.participatesInWeeklySwitch } }

    /// The agents whose driver installs a status-line usage feed, in `allCases` order.
    static var statusLineFeedAgents: [AgentKind] { allCases.filter { $0.harness.hasStatusLineFeed } }

    /// The harness that hosts the Operator chat (`launch.operator` in `compat/capabilities.json`).
    static var operatorAgent: AgentKind { allCases.first { $0.harness.supportsOperator } ?? defaultAgent }

    /// The default harness for turn-error wording when no session agent is known (`state.error` in `compat/capabilities.json`).
    static var errorReportingDefault: AgentKind { allCases.first { $0.harness.supportsErrorState } ?? defaultAgent }

    /// The first harness in canonical order, used as fallback when no agent preference is recorded yet.
    static var defaultAgent: AgentKind { allCases.first! }

    var harness: Harness {
        switch self {
        case .claude: return .claude
        case .codex: return .codex
        case .pi: return .pi
        case .agy: return .agy
        }
    }

    func harness(config: HarnessConfig) -> Harness {
        switch self {
        case .claude: return .claude(config: config.claude)
        case .codex: return .codex(config: config.codex)
        case .pi, .agy: return harness
        }
    }

    var displayName: String { harness.displayName }
}

/// Where an agent's model list comes from. `sources` are the files it is made from, in a fixed
/// order, which `ModelCatalogue` stamps to know when to read the list again.
enum ModelListing: Sendable {
    /// Read off files in the home, starting nothing.
    case files(sources: @Sendable (_ home: URL) -> [String], read: @Sendable (_ home: URL) -> [AgentModel])
    /// A launch of the CLI, whose answer is made from `sources` and the CLI itself: an upgrade can
    /// change the list too.
    case launch(sources: @Sendable (_ home: URL) -> [String],
                list: @Sendable (_ executable: String, _ runner: HarnessCommandRunner) throws -> [AgentModel])

    var launchesCLI: Bool {
        if case .launch = self { return true }
        return false
    }

    /// What the list is made from; `executable` is the CLI a launched list comes from.
    func sources(home: URL, executable: String?) -> [String] {
        switch self {
        case .files(let sources, _): return sources(home)
        case .launch(let sources, _):
            return sources(home) + (executable.map { [$0, ($0 as NSString).resolvingSymlinksInPath] } ?? [])
        }
    }

    /// `agent`'s list, read now. A launched list without its CLI is unavailable; a launch's failure
    /// is a `ModelListError`, which `ModelCatalogue` words.
    func read(_ agent: AgentKind, home: URL, executable: String?, runner: HarnessCommandRunner) throws -> [AgentModel] {
        switch self {
        case .files(_, let read): return read(home)
        case .launch(_, let list):
            guard let executable else { throw ModelListError.unavailable(agent) }
            return try list(executable, runner)
        }
    }
}

/// One place an agent keeps skills or commands, and how its CLI reads that place.
struct SkillRoot: Sendable {
    enum Kind: Sendable {
        /// Directories that hold a `SKILL.md`, each name put under `namespace` when there is one.
        /// `hidingNonInvocable` drops a skill whose frontmatter says `user-invocable: false`.
        case skills(namespace: String? = nil, hidingNonInvocable: Bool = false)
        /// Markdown commands, a subdirectory's namespaced with a colon.
        case commands(namespace: String? = nil)
        /// Every installed plugin's skills and commands, under `<url>/plugins`.
        case plugins(hidingNonInvocable: Bool = false)
    }

    /// `source` is what the place's completions are offered as; a plugin's are offered as that
    /// plugin's, whatever it says.
    var kind: Kind, url: URL, source: AgentCompletion.Source

    init(_ kind: Kind, _ url: URL, _ source: AgentCompletion.Source) {
        self.kind = kind; self.url = url; self.source = source
    }
}

/// A file in the app bundle's `hooks` folder that a driver installs.
enum BundledResource: Sendable {
    /// A script the agent runs from the bundle, taken by its path: there only when it can be run.
    case script(String)
    /// A file the driver writes into the agent's home, taken by its contents.
    case source(String)

    func load(fromHooks hooks: URL) -> String? {
        switch self {
        case .script(let name):
            let path = hooks.appendingPathComponent(name).path
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        case .source(let name):
            return try? String(contentsOf: hooks.appendingPathComponent(name), encoding: .utf8)
        }
    }
}
