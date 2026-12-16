import Foundation
import Testing
@testable import AiTermCore

@Suite struct DaemonTypesTests {
    @Test func nestedCommandsKeepTheirRawTextAndReferenceTheOriginalAgentRun() throws {
        let run = try JSONDecoder().decode(JobRun.self, from: Data("""
            {"id":"check","kind":"shell","text":"sleep 60","startedAt":3,"changes":[],
             "owner":{"id":"a","startedAt":1},"ownerLabel":"Watch release"}
            """.utf8))
        #expect(run.owner?.id == "a" && run.owner?.startedAt == 1 && run.ownerLabel == "Watch release")
        let item = try JSONDecoder().decode(WorkItem.self, from: Data("""
            {"kind":"shell","text":"sleep 60","holdsTurn":false,"ownerLabel":"Watch release","displayLabel":"Wait"}
            """.utf8))
        #expect(item.displayJob.label == "Watch release · Wait" && item.job.text == "sleep 60")
    }

    @Test func waitingDetailIsOptionalAndLiteral() throws {
        func decode(_ field: String) throws -> String? {
            let json = """
            {"sessionId":"s","windowId":"w","active":true,"work":[],"tabIndex":0,"agent":"claude","state":"needsInput","title":"","cwd":"/"\(field)}
            """
            return try JSONDecoder().decode(SessionInfo.self, from: Data(json.utf8)).statusDetail
        }
        #expect(try decode("") == nil)
        #expect(try decode(#","statusDetail":null"#) == nil)
        #expect(try decode(#","statusDetail":"**Allow** [tool]?" "#) == "**Allow** [tool]?")
    }

    @Test func workLabelsAreOptionalAndBlankLabelsUseTheRawFallback() throws {
        let work = try JSONDecoder().decode([WorkItem].self, from: Data(#"[{"kind":"shell","text":"npm test","holdsTurn":false},{"kind":"shell","text":"npm test","holdsTurn":true,"displayLabel":"Run tests"},{"kind":"shell","text":"npm test","holdsTurn":true,"displayLabel":"  "}]"#.utf8))
        #expect(work[0].displayLabel == nil)
        #expect(work.map(\.displayJob).map(\.label) == ["npm test", "Run tests", "npm test"])
        #expect(work.map(\.displayJob).map(\.isCommand) == [true, false, true])
        #expect(work.map(\.job).map(\.text) == ["npm test", "npm test", "npm test"])
    }
    /// A tab's work is one ordered list, each item saying whether it holds the turn.
    @Test func aSessionReadsItsWorkInOrderWithWhatHoldsTheTurn() throws {
        let session = try JSONDecoder().decode(SessionInfo.self, from: Data("""
            {"sessionId":"s","windowId":"w","active":false,"tabIndex":0,"agent":"claude","state":"working","title":"","cwd":"/",
             "work":[{"kind":"subagent","text":"Review","holdsTurn":true},{"kind":"shell","text":"npm test","holdsTurn":false}]}
            """.utf8))
        #expect(session.work == [WorkItem(kind: .subagent, text: "Review", holdsTurn: true),
                                 WorkItem(kind: .shell, text: "npm test", holdsTurn: false)])
    }
    /// A job is a run with its start and what became of it; a work item names its own, and an older helper names none.
    @Test func aSessionReadsItsJobsAsRuns() throws {
        func session(_ extra: String) throws -> SessionInfo {
            try JSONDecoder().decode(SessionInfo.self, from: Data("""
                {"sessionId":"s","windowId":"w","active":false,"tabIndex":0,"agent":"claude","state":"working","cwd":"/",
                 "work":[{"kind":"shell","text":"npm test","holdsTurn":false\(extra.isEmpty ? "" : #","id":"j","startedAt":102.5,"port":3000,"idleSince":8"#)}]\(extra)}
                """.utf8))
        }
        #expect(try session("").jobs == nil && session("").work[0].startedAt == nil)
        let read = try session(#","jobs":[{"id":"j","kind":"shell","text":"npm test","startedAt":102.5,"port":3000,"changes":[{"state":"idle","at":103},{"state":"melted","at":104}]}],"parentJob":{"id":"b","startedAt":7,"live":false},"turn":{"id":"t","at":5,"by":"prompt","text":"Fix it"}"#)
        #expect(try session("").turn == nil && read.turn == TurnInfo(id: "t", at: 5, by: .prompt, text: "Fix it"))
        #expect(try session("").parentJob == nil && read.parentJob == ParentJob(id: "b", startedAt: 7, live: false))
        #expect(read.jobs == [JobRun(id: "j", kind: .shell, text: "npm test", startedAt: 102.5, port: 3000,
                                     changes: [.init(state: .idle, at: 103), .init(state: .ended, at: 104)])])
        #expect(read.work[0].id == "j" && read.work[0].startedAt == 102.5 && read.work[0].port == 3000 && read.work[0].idleSince == 8)
    }
    /// A terminal's tab names its row, which adopts a window iTerm2 renumbered.
    @Test func aSessionReadsItsTerminalTag() throws {
        let id = UUID()
        let tagged = try JSONDecoder().decode(SessionInfo.self, from: Data("""
            {"sessionId":"s","windowId":"w","active":false,"work":[],"tabIndex":0,"agent":"shell","state":"idle","title":"","cwd":"/",
             "terminalId":"\(id.uuidString.lowercased())"}
            """.utf8))
        #expect(tagged.terminalUUID == id)
        let older = try JSONDecoder().decode(SessionInfo.self, from: Data("""
            {"sessionId":"s","windowId":"w","active":false,"work":[],"tabIndex":0,"agent":"shell","state":"idle","title":"","cwd":"/"}
            """.utf8))
        #expect(older.terminalId == nil && older.terminalUUID == nil)
    }

    /// A tab whose turn an API error ended says what stopped it, and for a usage limit when it resets.
    /// Each error is worded for what it means: a limit Claude Code may carry on from, a failure it won't.
    @Test func aSessionSaysWhatStoppedItsTurn() throws {
        let stopped = #"{"sessionId":"s1","windowId":"w1","active":false,"work":[],"tabIndex":0,"agent":"claude","state":"done","title":"","cwd":"/repo","stoppedOn":{"error":"rate_limit","resetsAt":1793017200}}"#
        let session = try JSONDecoder().decode(SessionInfo.self, from: Data(stopped.utf8))
        #expect(session.stoppedOn == StoppedOn(error: "rate_limit", resetsAt: 1_793_017_200))
        let older = #"{"sessionId":"s1","windowId":"w1","active":false,"work":[],"tabIndex":0,"agent":"claude","state":"done","title":"","cwd":"/repo"}"#
        #expect(try JSONDecoder().decode(SessionInfo.self, from: Data(older.utf8)).stoppedOn == nil)

        var brussels = Calendar(identifier: .gregorian)
        brussels.timeZone = try #require(TimeZone(identifier: "Europe/Brussels"))
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        func reason(_ error: String, _ resetsAt: Int? = nil) -> String {
            StoppedOn(error: error, resetsAt: resetsAt).reason(now: now, calendar: brussels)
        }
        #expect(reason("rate_limit", 1_793_017_200) == "stopped on its usage limit, resets 13:20; Claude Code may carry on by itself then")
        #expect(reason("rate_limit", 1_793_017_200 + 86_400) == "stopped on its usage limit, resets Tue 13:20; Claude Code may carry on by itself then")
        #expect(reason("rate_limit") == "stopped on its usage limit; Claude Code may carry on by itself once it resets")
        #expect(reason("billing_error") == "stopped on a billing error; it won’t carry on by itself")
        #expect(reason("authentication_failed") == "stopped because its sign-in failed; it won’t carry on by itself")
        #expect(reason("overloaded") == "stopped on an API error (overloaded); it won’t carry on by itself")
        #expect(reason("unknown") == "stopped on an API error; it won’t carry on by itself")
    }

    /// C4: a daemon built from a different worktree can send a `SessionAgent`/`SessionState` raw
    /// value this app has never heard of. Decoding it to `.shell`/`.idle` keeps that one session
    /// from failing the whole snapshot, instead of a `.helperUnreachable` reconnect loop.
    @Test func unknownAgentAndStateDecodeToTheirDefaultsInsteadOfFailing() throws {
        let json = #"{"sessionId":"s1","windowId":"w1","active":false,"work":[],"tabIndex":0,"taskId":null,"projectId":null,"agent":"gremlin","model":null,"state":"pondering","title":"","cwd":"/repo"}"#
        let info = try JSONDecoder().decode(SessionInfo.self, from: Data(json.utf8))
        #expect(info.agent == .shell)
        #expect(info.state == .idle)
    }

    @Test func aSnapshotCarryingAnUnknownAgentOrStateStillDecodesAsAWhole() throws {
        let json = #"{"protocolVersion":1,"connected":true,"sessions":[{"sessionId":"s1","windowId":"w1","active":false,"work":[],"tabIndex":0,"taskId":null,"projectId":null,"agent":"gremlin","model":null,"state":"pondering","title":"","cwd":"/repo"}],"usage":{"readings":[]}}"#
        let snapshot = try JSONDecoder().decode(DaemonSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.sessions.first?.agent == .shell)
        #expect(snapshot.sessions.first?.state == .idle)
    }

    @Test func unknownUsageVendorDecodesCleanlyAndIsIgnored() throws {
        let json = #"{"readings":[{"vendor":"claude","usage":{"fiveHour":{"usedPercent":15,"resetsAt":100},"sevenDay":null,"spend":null,"updatedAt":50}},{"vendor":"gremlin","usage":{"fiveHour":null,"sevenDay":null,"spend":null,"updatedAt":60}}]}"#
        let snapshot = try JSONDecoder().decode(UsageSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.readings.count == 2)
        #expect(snapshot[.claude]?.fiveHour?.usedPercent == 15)
        #expect(snapshot[.codex] == nil)
        #expect(snapshot.readings.last?.vendor == "gremlin")
        #expect(snapshot.readings.last?.agent == nil)
    }

    static let refused = "execution error: Not authorized to send Apple events to iTerm2. (-1743)"

    @Test func snapshotCarriesTheAuthErrorAndOlderDaemonsDecodeWithout() throws {
        let refused = #"{"protocolVersion":1,"connected":false,"itermAuthError":"execution error: Not authorized to send Apple events to iTerm2. (-1743)","sessions":[],"usage":{"readings":[]}}"#
        #expect(try JSONDecoder().decode(DaemonSnapshot.self, from: Data(refused.utf8)).itermAuthError == Self.refused)
        let older = #"{"protocolVersion":1,"connected":false,"sessions":[],"usage":{"readings":[]}}"#
        #expect(try JSONDecoder().decode(DaemonSnapshot.self, from: Data(older.utf8)).itermAuthError == nil)
    }

    @Test func cookieRequestsDecodeFromTheSnapshotAndTheEvent() throws {
        let asking = #"{"protocolVersion":1,"connected":false,"itermCookieRequest":3,"sessions":[],"usage":{"readings":[]}}"#
        #expect(try JSONDecoder().decode(DaemonSnapshot.self, from: Data(asking.utf8)).itermCookieRequest == 3)
        let older = #"{"protocolVersion":1,"connected":false,"sessions":[],"usage":{"readings":[]}}"#
        #expect(try JSONDecoder().decode(DaemonSnapshot.self, from: Data(older.utf8)).itermCookieRequest == nil)
        let line = Data(#"{"event":"iterm.cookieRequested","payload":{"requestId":4}}"#.utf8)
        #expect(try DaemonClient.decodeEvent("iterm.cookieRequested", from: line) == .itermCookieRequested(4))
    }

    @Test func eachCookieAnswerEncodesOnlyItsOwnFields() throws {
        func json(_ answer: ItermCookieAnswer) throws -> String {
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            return String(decoding: try encoder.encode(DaemonClient.CookieParams(requestId: 1, answer: answer)), as: UTF8.self)
        }
        #expect(try json(.granted(cookie: "c", key: "k")) == #"{"cookie":"c","key":"k","requestId":1}"#)
        #expect(try json(.notRunning) == #"{"notRunning":true,"requestId":1}"#)
        #expect(try json(.refused("no")) == #"{"error":"no","requestId":1}"#)
    }

    @Test func authFailedEventDecodesItsReason() throws {
        let line = Data(#"{"event":"iterm.auth_failed","payload":{"reason":"execution error: Not authorized to send Apple events to iTerm2. (-1743)"}}"#.utf8)
        #expect(try DaemonClient.decodeEvent("iterm.auth_failed", from: line) == .itermAuthFailed(Self.refused))
    }

    @Test func bannerWarnsWhileITerm2RefusesAndOtherwiseOnlyWaits() {
        let refusing = DaemonSnapshot(protocolVersion: 1, connected: false, sessions: [], usage: .empty, itermAuthError: Self.refused)
        #expect(ItermConnection.forSnapshot(refusing) == .refused(Self.refused))
        let banner = ItermConnection.forSnapshot(refusing).banner(waited: false)
        #expect(banner?.title == "iTerm2 refused AiTerm.")
        #expect(banner?.help == Self.refused)
        #expect(banner?.description == "In System Settings › Privacy & Security › Automation, turn on iTerm2 under AiTerm. AiTerm retries on its own within a minute.")

        #expect(ItermConnection.forSnapshot(DaemonSnapshot(protocolVersion: 1, connected: false, sessions: [], usage: .empty)).banner(waited: false) == nil)
        #expect(ItermConnection.forSnapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [], usage: .empty)).banner(waited: false) == nil)
    }

    @Test func connectedSnapshotCarriesTheITerm2VersionAndOlderDaemonsDecodeWithout() throws {
        let current = #"{"protocolVersion":1,"connected":true,"itermVersion":"3.7.2","itermAuthError":null,"sessions":[],"usage":{"readings":[]}}"#
        let snapshot = try JSONDecoder().decode(DaemonSnapshot.self, from: Data(current.utf8))
        #expect(ItermConnection.forSnapshot(snapshot) == .connected(version: "3.7.2"))
        let older = #"{"protocolVersion":1,"connected":true,"sessions":[],"usage":{"readings":[]}}"#
        #expect(ItermConnection.forSnapshot(try JSONDecoder().decode(DaemonSnapshot.self, from: Data(older.utf8)))
                == .connected(version: nil))
    }

    @Test func connectionBannersNameActionableProblemsAfterTheirGrace() {
        let helperTitle = "AiTerm’s helper isn’t working."
        let causes: [(ItermConnection, String)] = [
            (.helperMissing, "Reinstall AiTerm.app, which bundles the helper."),
            (.pythonMissing, "Python 3.11+ was not found. Install it with brew install python, then quit and reopen AiTerm."),
            (.helperFailing("exit 1"), "It keeps stopping: exit 1. Read why in \(ItermConnection.logPath)."),
            (.helperMismatch, "It is from another version. Quit and reopen AiTerm.app."),
        ]
        for (state, description) in causes {
            let expected = ConnectionBanner(title: helperTitle, description: description)
            #expect(state.banner(waited: false) == expected)
            #expect(state.banner(waited: true) == expected)
        }
        for state: ItermConnection in [.starting, .helperUnreachable] {
            #expect(state.banner(waited: false) == nil)
            #expect(state.banner(waited: true) == ConnectionBanner(title: helperTitle,
                description: "Read why in \(ItermConnection.logPath)."))
        }
        let notRunning = ConnectionBanner(title: "iTerm2 isn’t running.", opensIterm: true)
        #expect(ItermConnection.itermNotRunning.banner(waited: false) == notRunning)
        #expect(ItermConnection.itermNotRunning.banner(waited: true) == notRunning)
        #expect(ItermConnection.waitingForIterm.banner(waited: false) == nil)
        #expect(ItermConnection.waitingForIterm.banner(waited: true) == ConnectionBanner(
            title: "AiTerm isn’t connected to iTerm2.",
            description: "iTerm2 has to allow AiTerm’s connection. Settings shows what is missing.", opensSettings: true))
        let refused = ConnectionBanner(title: "iTerm2 refused AiTerm.",
            description: "In System Settings › Privacy & Security › Automation, turn on iTerm2 under AiTerm. AiTerm retries on its own within a minute.",
            help: "not allowed")
        #expect(ItermConnection.refused("not allowed").banner(waited: false) == refused)
        #expect(ItermConnection.refused("not allowed").banner(waited: true) == refused)
        for version: String? in [nil, "3.7.2"] {
            #expect(ItermConnection.connected(version: version).banner(waited: false) == nil)
            #expect(ItermConnection.connected(version: version).banner(waited: true) == nil)
        }
    }

    /// A helper's message is written for the protocol or by Python — "no such window or
    /// session: w3", an exception's text — and is logged, never shown. What the person reads is
    /// said by the code, in a sentence of its own, whatever the message was; a code only a newer
    /// helper knows still reads as one.
    @Test func whatThePersonReadsIsSaidByTheCodeNotTheHelpersMessage() {
        let message = "Traceback: KeyError('w3') in rpc_params"
        let codes: [DaemonError.Code] = DaemonError.Code.daemonCodes
            + [.incompatible, .timeout, .disconnected, .connectionUsed, .socket, .connect, .write, "a_newer_helpers_code"]
        for code in codes {
            let error = DaemonError(code: code, message: message)
            #expect(!error.localizedDescription.contains("KeyError"), "\(code)")
            #expect(error.localizedDescription.hasSuffix("."), "\(code) reads as a sentence")
            #expect(error.description == message, "the message stays what the log and a developer read")
        }
        func said(_ code: DaemonError.Code) -> String { DaemonError(code: code, message: message).localizedDescription }
        #expect(said(.itermUnavailable) == "iTerm2 isn’t connected.")
        #expect(said(.notFound) == "The iTerm2 window or tab is already gone.")
        #expect(said(.timeout) == "AiTerm’s helper didn’t answer in time; it may still finish.")
        #expect(said(.disconnected) == "AiTerm’s helper isn’t connected.")
        #expect(said(.unknownMethod) == "AiTerm’s helper is from another version.")
        #expect(said(.internal) == "AiTerm’s helper ran into a problem.")
    }

    /// A tab names the conversation its agent runs. No row draws it, so a
    /// new one redraws nothing.
    @Test func aSessionCarriesItsConversationWhenAvailable() throws {
        let named = #"{"sessionId":"s1","windowId":"w1","active":false,"work":[],"tabIndex":0,"taskId":null,"projectId":null,"agent":"codex","model":null,"state":"idle","title":"","cwd":"/repo","conversationId":"019a-thread"}"#
        let session = try JSONDecoder().decode(SessionInfo.self, from: Data(named.utf8))
        #expect(session.conversationId == "019a-thread")
        let older = #"{"sessionId":"s1","windowId":"w1","active":false,"work":[],"tabIndex":0,"taskId":null,"projectId":null,"agent":"codex","model":null,"state":"idle","title":"","cwd":"/repo"}"#
        #expect(try JSONDecoder().decode(SessionInfo.self, from: Data(older.utf8)).conversationId == nil)
        var renamed = session
        renamed.conversationId = "019b-thread"
        #expect(renamed.rowRelevant == session.rowRelevant, "no row draws a conversation")
    }

}
