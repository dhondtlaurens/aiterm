import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm

/// `read_task(lastMessage)` reads the worker's own conversation file, never its screen.
@Suite struct WorkerTranscriptTests {
    let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aiterm-transcripts-\(UUID().uuidString)")

    private func cleanUp() { try? FileManager.default.removeItem(at: home) }

    @discardableResult
    private func write(_ lines: [String], to path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func claudesLastReplyIsItsLastAssistantTextNotItsToolCall() throws {
        defer { cleanUp() }
        try write([
            #"{"type":"user","message":{"role":"user","content":"go"}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Should I also migrate the table?"}]}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{}}]}}"#,
        ], to: ".claude/projects/-Users-x-shop--worktrees-pluto-1/0d9c-conv.jsonl")
        #expect(TranscriptLocator(home: home).lastMessage(agent: .claude, conversation: "0d9c-conv") == "Should I also migrate the table?")
    }

    @Test func aCodexWorkerReadsOnlyItsConfiguredProfile() throws {
        defer { cleanUp() }
        let name = "sessions/2026/10/16/rollout-2026-10-16T09-00-00-019a-thread.jsonl"
        try write([#"{"type":"event_msg","payload":{"type":"agent_message","message":"Default"}}"#], to: ".codex/" + name)
        let locator = TranscriptLocator(home: home, config: HarnessConfig(codex: CodexConfig("~/Other Profile")))
        #expect(locator.file(agent: .codex, conversation: "019a-thread") == nil)
        try write([#"{"type":"event_msg","payload":{"type":"agent_message","message":"Selected"}}"#], to: "Other Profile/" + name)
        #expect(locator.lastMessage(agent: .codex, conversation: "019a-thread") == "Selected")
    }

    @Test func codexsLastReplyIsItsLastAgentMessage() throws {
        defer { cleanUp() }
        try write([
            #"{"type":"session_meta","payload":{"id":"019a-thread"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"First."}]}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"Tests pass. Commit 4f2a91c."}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#,
        ], to: ".codex/sessions/2026/10/16/rollout-2026-10-16T09-00-00-019a-thread.jsonl")
        #expect(TranscriptLocator(home: home).lastMessage(agent: .codex, conversation: "019a-thread") == "Tests pass. Commit 4f2a91c.")
    }

    /// Antigravity's last model step with text; one that only calls tools, or an error step, says nothing.
    /// Records as agy 1.5.18 writes them, shortened.
    @Test func antigravitysLastReplyIsItsLastPlannerResponseWithText() throws {
        defer { cleanUp() }
        try write([
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\ngo\n</USER_REQUEST>"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4-neon-high","content":"Should I also migrate the table?"}"#,
            #"{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm test"}}]}"#,
            #"{"step_index":3,"source":"MODEL","type":"GENERIC","status":"ERROR","error":"tool call denied by pre-tool hook: "}"#,
        ], to: ".gemini/antigravity-cli/brain/c62469da-conv/.system_generated/logs/transcript.jsonl")
        let locator = TranscriptLocator(home: home)
        #expect(locator.lastMessage(agent: .agy, conversation: "c62469da-conv") == "Should I also migrate the table?")
        #expect(locator.lastMessage(agent: .agy, conversation: "another-conv") == nil)
        #expect(locator.lastMessage(agent: .pi, conversation: "c62469da-conv") == nil)
    }

    @Test func onlyTheEndOfALongTranscriptIsRead() throws {
        defer { cleanUp() }
        let filler = String(repeating: "x", count: 1000)
        let lines = (0..<700).map { #"{"type":"user","message":{"role":"user","content":"\#(filler)\#($0)"}}"# }
            + [#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Done."}]}}"#]
        let file = try write(lines, to: ".claude/projects/p/long.jsonl")
        #expect(WorkerTranscript.lastMessage(in: file, agent: .claude) == "Done.")
    }

    private let assistantLine = { (text: String) in
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    @Test func aReplyIsReadAgainOnlyWhenItsFileChanged() throws {
        defer { cleanUp() }
        let file = try write([assistantLine("First.")], to: ".claude/projects/p/cached.jsonl")
        let locator = TranscriptLocator(home: home)
        let first = try #require(locator.lastReply(agent: .claude, conversation: "cached"))
        let unchanged = try #require(locator.lastReply(agent: .claude, conversation: "cached"))
        #expect(first.text == "First.")
        #expect(unchanged.text == first.text && unchanged.identity == first.identity && unchanged.fingerprint == first.fingerprint)

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((assistantLine("Second.") + "\n").utf8))
        #expect(locator.lastReply(agent: .claude, conversation: "cached")?.text == "Second.")
    }

    private func userLine(_ size: Int) -> String {
        #"{"type":"user","message":{"role":"user","content":"\#(String(repeating: "u", count: size))"}}"#
    }

    @Test func aReplyBeforeTheTailWindowIsNotRead() throws {
        defer { cleanUp() }
        let lines = [assistantLine("Early.")] + (0..<700).map { _ in userLine(1000) }
        let file = try write(lines, to: ".claude/projects/p/early.jsonl")
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        #expect(size > WorkerTranscript.tailBytes)
        #expect(WorkerTranscript.lastMessage(in: file, agent: .claude) == nil)
    }

    @Test func aTailThatStartsMidRecordDropsThePartialLineAndStillFindsTheReply() throws {
        defer { cleanUp() }
        let straddler = assistantLine("Partial." + String(repeating: "p", count: 2000))
        let reply = assistantLine("Whole.")
        var after = [String]()
        var afterBytes = reply.utf8.count + 1
        while afterBytes < WorkerTranscript.tailBytes - 1000 {
            let line = userLine(60)
            after.append(line)
            afterBytes += line.utf8.count + 1
        }
        // The window starts inside `straddler`: it reaches back less than its length from its end.
        #expect(afterBytes < WorkerTranscript.tailBytes && afterBytes + straddler.utf8.count > WorkerTranscript.tailBytes)
        let file = try write((0..<20).map { _ in userLine(1000) } + [straddler] + after + [reply], to: ".claude/projects/p/straddle.jsonl")
        #expect(WorkerTranscript.lastMessage(in: file, agent: .claude) == "Whole.")
        // The straddling record cut off at the boundary is dropped, not read: with no reply after it, nothing is found.
        let alone = try write((0..<20).map { _ in userLine(1000) } + [straddler] + after, to: ".claude/projects/p/alone.jsonl")
        #expect(WorkerTranscript.lastMessage(in: alone, agent: .claude) == nil)
    }

    @Test func aConversationIdThatIsAPathFindsNothing() {
        defer { cleanUp() }
        #expect(WorkerTranscript.file(agent: .claude, conversation: "../../etc/passwd", home: home, config: HarnessConfig()) == nil)
        #expect(TranscriptLocator(home: home).lastMessage(agent: .codex, conversation: "missing") == nil)
    }
}

extension WorkerTranscriptTests {
    /// Claude keeps its conversations under the folder the login shell's `CLAUDE_CONFIG_DIR` names.
    @Test func claudesConversationIsReadFromTheConfiguredFolder() throws {
        defer { cleanUp() }
        func reply(_ text: String) -> String { #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"# }
        try write([reply("From ~/.claude.")], to: ".claude/projects/-Users-x-shop/0d9c-conv.jsonl")
        try write([reply("From the profile.")], to: "profile/projects/-Users-x-shop/0d9c-conv.jsonl")
        let config = HarnessConfig(claude: ClaudeConfig("~/profile"))
        #expect(TranscriptLocator(home: home, config: config).lastMessage(agent: .claude, conversation: "0d9c-conv") == "From the profile.")
        try FileManager.default.removeItem(at: home.appendingPathComponent("profile"))
        #expect(WorkerTranscript.file(agent: .claude, conversation: "0d9c-conv", home: home, config: config) == nil,
                "a conversation only ~/.claude holds is another configuration's")
    }
}
