import Foundation

/// PI has no sandbox: its tool set keeps it to reading, with extensions and MCP servers off.
private let piReadingTools = ["read", "grep", "find", "ls"]
private let piHeadlessOptions = ["--no-session", "--no-extensions", "--no-mcp", "--no-skills", "--no-prompt-templates", "--no-approve", "--offline"]

extension Harness {
    static let pi: Harness = Harness(
        agent: .pi, executable: "pi", displayName: "PI",
        shortName: "PI", reportsOwnUsage: false, participatesInWeeklySwitch: false,
        usagePageURL: nil,
        hasStatusLineFeed: false,
        statusLineOriginalFilename: "statusline-original-pi.cmd",
        statusLineInstalled: nil,
        configDirectory: nil,
        isUncorroborated: nil,
        makeUsageResetsReader: nil,
        installCommand: "curl -fsSL https://pi.dev/install.sh | sh",
        fallbackEfforts: ["off", "minimal", "low", "medium", "high", "xhigh", "max"], defaultEffort: "medium",
        noModelsExplanation: "No PI providers are signed in. Run /login in PI.",
        skillSigil: "/", skillListArguments: ["--offline", "--mode", "rpc", "--no-session", "--no-extensions", "--no-mcp"],
        skillListInput: #"{"type":"get_commands","id":"aiterm-skills"}"# + "\n",
        nativeSkills: { query, disk, projectPath, home in
            guard let projectPath else { return disk }
            struct Reply: Decodable {
                struct Payload: Decodable {
                    struct Command: Decodable {
                        struct Info: Decodable { let scope: String }
                        let name: String, source: String, description: String?, sourceInfo: Info?
                    }
                    let commands: [Command]
                }
                let id: String, type: String, command: String, success: Bool, data: Payload?
            }
            let project = URL(fileURLWithPath: projectPath, isDirectory: true)
            guard let output = query(.pi, project, ["HOME": home.path, "PI_OFFLINE": "1"]) else { return disk }
            var native: [AgentCompletion] = []
            for line in output.split(whereSeparator: \.isNewline) {
                guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8)),
                      reply.id == "aiterm-skills", reply.type == "response", reply.command == "get_commands" else { continue }
                guard reply.success, let payload = reply.data else { break }
                // A skill from a scope this reader does not know is left out; the others stay.
                for item in payload.commands where item.source == "skill" {
                    guard item.name.hasPrefix("skill:"), let scope = item.sourceInfo?.scope,
                          ["user", "project"].contains(scope) else { continue }
                    native.append(AgentCompletion(name: item.name, kind: .skill, detail: item.description,
                                                  source: scope == "project" ? .project : .user))
                }
                break
            }
            let named = Set(disk.map(\.name))
            return SkillCatalog.ordered(disk + native.filter { !named.contains($0.name) })
        },
        transcriptFile: nil,
        parseTranscriptReply: nil,
        hookEndpoint: "/hook/pi",
        bundledResource: .source("pi-aiterm-status.ts"),
        promptFlag: [],
        launchArguments: { Harness.pi.modelArguments(model: $0, reasoning: $1) },
        modelArguments: { model, reasoning in
            ["--model", model] + (reasoning.map { ["--thinking", $0] } ?? [])
        },
        readOnlyLaunchArguments: nil,
        workerArguments: nil,
        workerGuardSetup: nil,
        workerGuardShimArguments: nil,
        readOnlyHeadless: { prompt, _, _, _, model, reasoning in
            let effort = reasoning.flatMap { Harness.pi.fallbackEfforts.contains($0) ? $0 : nil }
            // PI reads any path; `--` keeps a prompt starting with a dash the prompt.
            return ["-p"] + piHeadlessOptions + ["--tools", piReadingTools.joined(separator: ",")]
                + (model.isEmpty ? [] : Harness.pi.modelArguments(model: model, reasoning: effort)) + ["--", prompt]
        },
        readsAnswerFromFile: false,
        headlessAnswer: { stdout, _ in stdout },
        resumeArguments: { ["--session", $0] }, // a session id or file
        models: .launch(sources: { PiModelCatalog.sources(home: $0) },
                        list: { try PiModelCatalog.discover(executable: $0, runner: $1) }),
        skillRoots: { home, project in
            // PI runs a skill as `/skill:<name>`.
            let user = home.appendingPathComponent(".pi/agent")
            var roots = [SkillRoot(.skills(namespace: "skill"), user.appendingPathComponent("skills"), .user),
                         SkillRoot(.skills(namespace: "skill"), home.appendingPathComponent(".agents/skills"), .user),
                         SkillRoot(.commands(), user.appendingPathComponent("prompts"), .user)]
            if let project {
                roots += [SkillRoot(.skills(namespace: "skill"), project.appendingPathComponent(".pi/skills"), .project),
                          SkillRoot(.skills(namespace: "skill"), project.appendingPathComponent(".agents/skills"), .project),
                          SkillRoot(.commands(), project.appendingPathComponent(".pi/prompts"), .project)]
            }
            return roots
        },
        makeDriver: { home, endpoint, _, source in source.map { PiDriver(home: home, endpoint: endpoint, source: $0) } },
        prepareSessionBundle: { context in
            guard let source = context.resources[.pi] else { return nil }
            if case .present(let globalText) = UserConfigFile(home: context.home, PiDriver.path).readText(),
               PiDriver.isLegacyOwned(globalText, targeting: context.endpoint) {
                return nil
            }
            let sessions = try SessionBundle.ensureSessionsDirectory(home: context.home)
            let piDir = sessions.appendingPathComponent("pi")
            try SessionBundle.ensurePrivateDirectory(piDir)
            let extURL = piDir.appendingPathComponent("aiterm-status.ts")
            let rendered = PiDriver.render(source: source, endpoint: context.endpoint, sessionBundle: true)
            try SessionBundle.writeIfChanged(Data(rendered.utf8), to: extURL)
            return SessionBundle(
                arguments: ["-e", extURL.path],
                environment: ["AITERM_SESSION_BUNDLE": "1"]
            )
        }
    )
}
