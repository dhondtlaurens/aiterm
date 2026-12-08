import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
import AiTermTestSupport

/// The compatibility check's captures (`daemon/tests/fixtures/compat/`, `scripts/compat-check.sh`)
/// read by the Operator's transcript reader, which lives in the app: the last thing a Claude Code,
/// Codex or Antigravity worker said, from its own conversation file, found by the conversation id its
/// hooks posted.
@Suite struct CompatTranscriptTests {
    static let captures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("daemon/tests/fixtures/compat")

    /// The conversation the capture's first prompt went to, as its prompt's post named it (Claude's and
    /// Codex's UserPromptSubmit, Antigravity's PreInvocation): the main session, where the scripted turns ran.
    static func conversation(_ agent: AgentKind) throws -> String {
        let (event, eventKey, idKey) = agent == .agy ? ("PreInvocation", "hookEventName", "conversationId")
                                                     : ("UserPromptSubmit", "hook_event_name", "session_id")
        let posts = try String(contentsOf: captures.appendingPathComponent("\(agent.rawValue)/posts.jsonl"), encoding: .utf8)
        for line in posts.split(separator: "\n") {
            let post = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
            if let body = post?["body"] as? [String: Any], body[eventKey] as? String == event, let id = body[idKey] as? String {
                return id
            }
        }
        Issue.record("the \(agent.rawValue) capture names no \(event)")
        throw CancellationError()
    }

    /// A home whose `relative` folder is the capture's `agent` folder, where WorkerTranscript looks.
    static func home(linking relative: String, to agent: AgentKind) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("compat-home-\(UUID().uuidString)")
        let link = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: captures.appendingPathComponent(agent.rawValue))
        return home
    }

    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func claudesConversationFileGivesItsLastReply() throws {
        let config = HarnessConfig(claude: ClaudeConfig(Self.captures.appendingPathComponent("claude").path))
        let file = try #require(WorkerTranscript.file(agent: .claude, conversation: try Self.conversation(.claude),
                                                      home: FileManager.default.temporaryDirectory, config: config),
                                "the conversation is not at projects/<folder>/<id>.jsonl")
        let reply = WorkerTranscript.lastMessage(in: file, agent: .claude)
        #expect(reply?.isEmpty == false, "no assistant reply reads from Claude's conversation file")
    }

    @Test(.enabled(if: CompatAgent.runs(.codex)))
    func codexsRolloutGivesItsLastReply() throws {
        // WorkerTranscript looks under <home>/.codex/sessions; the capture keeps them at codex/sessions.
        let home = try Self.home(linking: ".codex", to: .codex)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try #require(WorkerTranscript.file(agent: .codex, conversation: try Self.conversation(.codex), home: home,
                                                      config: HarnessConfig()),
                                "the rollout is not at sessions/<yyyy>/<mm>/<dd>/rollout-…-<id>.jsonl")
        let reply = WorkerTranscript.lastMessage(in: file, agent: .codex)
        #expect(reply?.isEmpty == false, "no assistant reply reads from Codex's rollout")
    }

    @Test(.enabled(if: CompatAgent.runs(.agy)))
    func antigravitysTranscriptGivesItsLastReply() throws {
        // WorkerTranscript looks under <home>/.gemini/antigravity-cli/brain; the capture keeps it at agy/brain.
        let home = try Self.home(linking: ".gemini/antigravity-cli", to: .agy)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try #require(WorkerTranscript.file(agent: .agy, conversation: try Self.conversation(.agy), home: home,
                                                      config: HarnessConfig()),
                                "the transcript is not at brain/<id>/.system_generated/logs/transcript.jsonl")
        let reply = WorkerTranscript.lastMessage(in: file, agent: .agy)
        #expect(reply?.isEmpty == false, "no model reply reads from Antigravity's transcript")
    }
}
