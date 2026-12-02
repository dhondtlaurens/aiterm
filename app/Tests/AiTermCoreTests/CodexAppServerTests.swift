import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

/// The conversation with `codex app-server`, against `/bin/sh` scripts standing in for the server.
@Suite(.blocking) struct CodexAppServerTests {
    private func converse(_ script: String, timeout: TimeInterval = 5) -> (reply: Data?, seconds: TimeInterval) {
        let start = Date()
        let reply = CodexAppServer.readRateLimits(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                                  environment: ["PATH": "/usr/bin:/bin"], timeout: timeout)
        return (reply, Date().timeIntervalSince(start))
    }

    @Test func theReplyToTheReadIsReturnedAndTheServerEnded() throws {
        // Like the real server: it answers initialize, waits for the read, says something else first, then answers it
        // and stays up — so the conversation has to end it.
        let script = """
        read a; echo '{"id":1,"result":{"userAgent":"x"}}'
        read b; read c
        echo '{"method":"account/rateLimits/updated","params":{}}'
        echo '{"id":2,"result":{"rateLimitResetCredits":{"availableCount":1,"credits":[]}}}'
        sleep 30
        """
        let (reply, seconds) = converse(script)
        let data = try #require(reply)
        #expect(UsageResets.codex(rateLimitsRead: data, readAt: 0)?.available == 1)
        #expect(seconds < 4)
    }

    @Test func aServerThatSaysNothingIsEndedAtTheDeadline() {
        let (reply, seconds) = converse("read a; read b; read c; sleep 30", timeout: 0.5)
        #expect(reply == nil)
        #expect(seconds < 4)
    }

    @Test func aServerThatEndsBeforeTheReadOrRefusesItGivesNothing() {
        #expect(converse(#"read a; echo '{"id":1,"result":{}}'"#).reply == nil)
        #expect(converse(#"read a; read b; read c; echo '{"id":2,"error":{"code":-32600,"message":"not signed in"}}'; sleep 30"#).reply == nil)
    }

    /// A launcher that fails at once, before reading anything — a broken install — must not take AiTerm with it:
    /// no request is written to a server that has gone.
    @Test func aServerThatExitsWithoutReadingGivesNothing() {
        #expect(converse("exit 1").reply == nil)
        #expect(converse("exec 0<&-; exit 1").reply == nil)
    }

    @Test func aMissingExecutableGivesNothing() {
        #expect(CodexAppServer.readRateLimits(executable: URL(fileURLWithPath: "/nonexistent/codex"), environment: [:], timeout: 1) == nil)
    }

    @Test func onlyTheReadsReplyIsAnAnswer() {
        #expect(CodexAppServer.answer(in: Data(#"{"id":1,"result":{}}"#.utf8)) == nil)
        #expect(CodexAppServer.answer(in: Data(#"{"method":"x"}"#.utf8)) == nil)
        #expect(CodexAppServer.answer(in: Data("not json".utf8)) == nil)
        #expect(CodexAppServer.answer(in: Data(#"{"id":true,"result":{}}"#.utf8)) == nil)
        #expect(CodexAppServer.answer(in: Data(#"{"id":2,"result":null}"#.utf8)) == .error)
        #expect(CodexAppServer.answer(in: Data(#"{"id":2,"result":{"a":1}}"#.utf8)) == .result(Data(#"{"a":1}"#.utf8)))
    }

    @Test func aReaderWithoutCodexReadsNothing() {
        #expect(LiveCodexResetsReader(locate: { nil }).read(now: 0) == nil)
    }
}
