import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

@MainActor @Suite(.blocking) struct DaemonConnectionControllerTests {
    /// How many times the app sends the background preference to a daemon whose first snapshot
    /// says `connectedAtAttach`, and which — when it was not — then connects iTerm2 and says so.
    private func backgroundSends(connectedAtAttach: Bool) async throws -> Int {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-background-\(UUID().uuidString).log")
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys
path,log,attached=sys.argv[1:]
s=socket.socket(socket.AF_UNIX)
s.bind(path);s.listen()
c,_=s.accept()
snapshots=0
with c:
 f=c.makefile('rb')
 for line in f:
  message=json.loads(line)
  method=message['method']
  with open(log,'a') as output: output.write(method+'\\n')
  if method=='workspace.snapshot':
   snapshots+=1
   result={'protocolVersion':1,'connected':attached=='1' or snapshots>1,'sessions':[],'usage':{'readings':[]}}
   c.sendall((json.dumps({'id':message['id'],'result':result})+'\\n').encode())
   if snapshots==1 and attached!='1':
    c.sendall((json.dumps({'event':'iterm.connected','payload':{'version':'3.7.2'}})+'\\n').encode())
  else:
   c.sendall((json.dumps({'id':message['id'],'result':{}})+'\\n').encode())
""", arguments: [log.path, connectedAtAttach ? "1" : "0"])

        let preferences = InterfacePreferences.scratch()
        preferences.matchItermBackground = true
        let controller = AppController(preferences: preferences)
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority,
            onClient: { controller.helper.setDaemonClient($0) },
            onStatus: { _ in },
            onEvent: { controller.helper.handle($0) })
        defer {
            connection.stop()
            server.stop()
            try? FileManager.default.removeItem(at: log)
        }
        connection.start()

        func backgroundRequestCount() -> Int {
            let methods = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            return methods.split(separator: "\n").count { $0 == "interface.setMatchItermBackground" }
        }
        await eventually { backgroundRequestCount() >= 1 }
        // Absence: a second send, if there were one, follows the first within a turn or two.
        try await Task.sleep(for: .milliseconds(200))
        return backgroundRequestCount()
    }

    /// The daemon applies the preference only while iTerm2 is connected, so it is sent once, when
    /// iTerm2 connects. Without iTerm2 at the attach, that is its `iterm.connected`, after the app
    /// attached. A daemon that already has iTerm2 (reached again after the app's socket dropped)
    /// sends no `iterm.connected`: the attach snapshot is the only news.
    @Test(arguments: [false, true])
    func thePersistedBackgroundPreferenceIsSentOncePerDaemon(connectedAtAttach: Bool) async throws {
        #expect(try await backgroundSends(connectedAtAttach: connectedAtAttach) == 1)
    }

    @Test func socketLossReconnectsWhileServerStaysAliveAndStopEndsRetries() async throws {
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import socket,json,sys
s=socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1]);s.listen()
count=0
while True:
 c,_=s.accept();count+=1
 with c:
  f=c.makefile('rb')
  for line in f:
   m=json.loads(line)
   result={'protocolVersion':1,'connected':True,'sessions':[],'usage':{'readings':[]}}
   c.sendall((json.dumps({'id':m['id'],'result':result})+'\\n').encode())
   if count==1: break
  f.close()
""")
        defer { server.stop() }
        var snapshots = 0, activeClients = 0
        // A 10 ms retry, so the reconnect is seen in a blink and the window below is several of them.
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, onClient: { if $0 != nil { activeClients += 1 } },
                                          onStatus: { _ in }, onEvent: { if case .snapshot = $0 { snapshots += 1 } },
                                          backoff: { _ in 0.01 })
        connection.start()
        connection.start() // idempotent: no second connection lifetime
        await eventually { snapshots >= 2 }
        #expect(snapshots >= 2)
        #expect(server.isRunning)
        connection.stop()
        let count = activeClients
        // Absence: ten retries' worth, in which a connection that outlived `stop()` would have reconnected.
        try await Task.sleep(for: .milliseconds(100))
        #expect(activeClients == count)
    }

    /// iTerm2 connecting asks the helper for a fresh snapshot, whose reply comes back through
    /// the event stream. Waiting for it before reading on held every event behind it — a closed
    /// window, a session's status — for as long as the helper took, up to the request timeout.
    @Test func eventsAfterItermConnectsDoNotWaitForItsSnapshot() async throws {
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys,time
s=socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1]);s.listen()
c,_=s.accept()
snapshots=0
with c:
 f=c.makefile('rb')
 for line in f:
  m=json.loads(line)
  if m['method']!='workspace.snapshot': continue
  snapshots+=1
  if snapshots==1:
   result={'protocolVersion':1,'connected':False,'sessions':[],'usage':{'readings':[]}}
   c.sendall((json.dumps({'id':m['id'],'result':result})+'\\n').encode())
   c.sendall((json.dumps({'event':'iterm.connected','payload':{'version':'3.7.2'}})+'\\n').encode())
  else:
   # The snapshot asked for on iterm.connected is never answered; the event after it must arrive.
   c.sendall((json.dumps({'event':'window.closed','payload':{'windowId':'w1'}})+'\\n').encode())
""")
        defer { server.stop() }
        var events: [DaemonEvent] = []
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, onClient: { _ in }, onStatus: { _ in },
                                          onEvent: { events.append($0) })
        connection.start()
        defer { connection.stop() }
        await eventually { events.contains(.windowClosed("w1")) }

        #expect(events.contains(.itermConnected("3.7.2")))
    }

    /// C4: a snapshot this app's `Decodable`s cannot parse at all (as opposed to one carrying an
    /// unknown enum raw value, which decodes tolerantly) is a daemon this app cannot fully speak
    /// to — the same `.helperMismatch` as an explicit protocol-version refusal, not a retryable
    /// `.helperUnreachable`.
    @Test func aSnapshotDecodingFailureIsAHelperMismatchNotAnUnreachableHelper() async throws {
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys
s=socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1]);s.listen()
c,_=s.accept()
with c:
 f=c.makefile('rb')
 for line in f:
  m=json.loads(line)
  # No protocolVersion: a shape this app's Decodable cannot parse at all.
  result={'connected':True,'sessions':[],'usage':{'readings':[]}}
  c.sendall((json.dumps({'id':m['id'],'result':result})+'\\n').encode())
""")
        defer { server.stop() }
        var states: [ItermConnection] = []
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, onClient: { _ in },
                                          onStatus: { if states.last != $0 { states.append($0) } }, onEvent: { _ in })
        connection.start()
        defer { connection.stop() }
        await eventually { !states.isEmpty }

        #expect(states.first == .helperMismatch, "a snapshot the app cannot decode must not be blamed on iTerm2 being unreachable, got \(states)")
    }

    /// A helper that sends an event this app knows but cannot read sends it again
    /// on every connection. That is a helper this app cannot speak to, as an unreadable snapshot
    /// is — not an unreachable one — and a connection that ends that soon after its snapshot does
    /// not earn a fresh backoff: the retries slow down rather than reconnecting once a second.
    @Test func aHelperWhoseEventsCannotBeReadIsAMismatchAndItsRetriesBackOff() async throws {
        let (attempts, states) = try await retries(steadyAfter: .seconds(5))
        #expect(Array(attempts.prefix(3)) == [0, 1, 2], "each short-lived connection climbs the backoff")
        #expect(states.contains(.helperMismatch), "got \(states)")
        #expect(!states.contains(.helperUnreachable), "a helper that answered is not unreachable, got \(states)")
    }

    /// A connection that held long enough is a helper that works: its end starts the backoff over.
    @Test func aConnectionThatHeldStartsTheBackoffOver() async throws {
        let (attempts, _) = try await retries(steadyAfter: .zero)
        #expect(Array(attempts.prefix(3)) == [0, 0, 0])
    }

    /// The backoff's first three attempts, and every status said, against a helper that answers
    /// each connection's snapshot and then sends a `session.changed` this app cannot read.
    private func retries(steadyAfter: Duration) async throws -> (attempts: [Int], states: [ItermConnection]) {
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys
s=socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1]);s.listen()
while True:
 c,_=s.accept()
 with c:
  f=c.makefile('rb')
  for line in f:
   m=json.loads(line)
   result={'protocolVersion':1,'connected':True,'sessions':[],'usage':{'readings':[]}}
   c.sendall((json.dumps({'id':m['id'],'result':result})+'\\n').encode())
   # session.changed without the session it is about: a shape this app cannot read.
   c.sendall((json.dumps({'event':'session.changed','payload':{'sessionId':'s1'}})+'\\n').encode())
  f.close()
""")
        defer { server.stop() }
        var states: [ItermConnection] = []
        let attempts = Attempts()
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, onClient: { _ in },
                                          onStatus: { if states.last != $0 { states.append($0) } }, onEvent: { _ in },
                                          backoff: { attempts.record($0); return 0.01 }, steadyAfter: steadyAfter)
        connection.start()
        defer { connection.stop() }
        await eventually { attempts.all.count >= 3 }
        return (attempts.all, states)
    }

    @Test func refusedITerm2AuthenticationIsAWarningFromTheSnapshotAndFromTheEvent() async throws {
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys,time
s=socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1]);s.listen()
c,_=s.accept()
with c:
 f=c.makefile('rb')
 for line in f:
  m=json.loads(line)
  result={'protocolVersion':1,'connected':False,'itermAuthError':'first refusal','sessions':[],'usage':{'readings':[]}}
  c.sendall((json.dumps({'id':m['id'],'result':result})+'\\n').encode())
  c.sendall((json.dumps({'event':'iterm.disconnected','payload':{}})+'\\n').encode())
  c.sendall((json.dumps({'event':'iterm.auth_failed','payload':{'reason':'second refusal'}})+'\\n').encode())
  time.sleep(5)
""")
        defer { server.stop() }
        var states: [ItermConnection] = []
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, onClient: { _ in },
                                          onStatus: { if states.last != $0 { states.append($0) } }, onEvent: { _ in })
        connection.start()
        defer { connection.stop() }
        await eventually { states.count >= 3 }

        #expect(states == [.refused("first refusal"), .waitingForIterm, .refused("second refusal")], "got \(states)")
        #expect(states.first?.banner(waited: false)?.title == "iTerm2 refused AiTerm.")
    }

    /// The helper's request reaches the app in the bootstrap snapshot and, later, as an event; a
    /// second snapshot repeating the first request must not fetch a second single-use cookie.
    @Test func cookieRequestsFromTheSnapshotAndTheEventAreEachAnsweredOnce() async throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-cookie-\(UUID().uuidString).log")
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys
path,log=sys.argv[1:]
s=socket.socket(socket.AF_UNIX)
s.bind(path);s.listen()
c,_=s.accept()
snapshots=0
with c:
 f=c.makefile('rb')
 for line in f:
  m=json.loads(line)
  if m['method']=='workspace.snapshot':
   snapshots+=1
   result={'protocolVersion':1,'connected':False,'itermCookieRequest':7,'sessions':[],'usage':{'readings':[]}}
   c.sendall((json.dumps({'id':m['id'],'result':result})+'\\n').encode())
  else:
   with open(log,'a') as out: out.write(json.dumps(m['params'],sort_keys=True)+'\\n')
   c.sendall((json.dumps({'id':m['id'],'result':{'accepted':True}})+'\\n').encode())
   if m['params']['requestId']==7:
    c.sendall((json.dumps({'event':'iterm.cookieRequested','payload':{'requestId':8}})+'\\n').encode())
""", arguments: [log.path])
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: log)
        }
        var asked = 0
        var states: [ItermConnection] = []
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, onClient: { _ in },
                                          onStatus: { if states.last != $0 { states.append($0) } }, onEvent: { _ in },
                                          requestCookie: {
                                              asked += 1
                                              return asked == 1 ? .notRunning : .granted(cookie: "c2", key: "k")
                                          })
        connection.start()
        defer { connection.stop() }
        func answers() -> [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        await eventually { answers().count >= 2 }
        // A later snapshot still showing request 7 is not answered again. Absence: an answer to it
        // would be asked for from the turn that handles the snapshot's event.
        await connection.refresh()
        try await Task.sleep(for: .milliseconds(150))

        #expect(answers() == [#"{"notRunning": true, "requestId": 7}"#, #"{"cookie": "c2", "key": "k", "requestId": 8}"#])
        #expect(asked == 2)
        #expect(states == [.waitingForIterm, .itermNotRunning, .waitingForIterm], "got \(states)")
    }
}

/// The backoff's attempts, as the connection asks for them from its retry loop.
private final class Attempts: Sendable {
    private let asked = Mutex<[Int]>([])
    var all: [Int] { asked.withLock { $0 } }
    func record(_ attempt: Int) { asked.withLock { $0.append(attempt) } }
}

extension DaemonConnectionControllerTests {
    @Test func everyConnectionSendsTheAppsClaudeDirectoryBeforeItsSnapshot() async throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys
path,log=sys.argv[1:]
s=socket.socket(socket.AF_UNIX);s.bind(path);s.listen()
for _ in range(2):
 c,_=s.accept()
 with c:
  message=json.loads(c.makefile('rb').readline())
  with open(log,'a') as f: f.write(json.dumps(message)+'\\n')
  result={'protocolVersion':1,'connected':False,'sessions':[],'usage':{'readings':[]},'claudeConfigDirectory':message['params']['claudeConfigDirectory']}
  c.sendall((json.dumps({'id':message['id'],'result':result})+'\\n').encode())
""", arguments: [log.path])
        let directory = "/tmp/Claude Profile"
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, claudeConfigDirectory: directory,
                                          onClient: { _ in }, onStatus: { _ in }, onEvent: { _ in }, backoff: { _ in 0.01 })
        defer { connection.stop(); server.stop(); try? FileManager.default.removeItem(at: log) }
        connection.start()
        await eventually { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count == 2 }
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        for line in lines {
            let request = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            #expect(request["method"] as? String == "workspace.snapshot")
            #expect((request["params"] as? [String: String])?["claudeConfigDirectory"] == directory)
        }
    }
}

extension DaemonConnectionControllerTests {
    @Test func refreshSendsTheClaudeDirectoryAndDeliversASnapshot() async throws {
        let server = FakeSocketServer(path: "/tmp/aiterm-test-\(UUID().uuidString.prefix(8)).sock")
        server.handler = { request in
            if request["method"] as? String == "connection.authenticate" {
                return ["id": request["id"]!, "result": [:]]
            }
            let params = request["params"] as? [String: String]
            return ["id": request["id"]!, "result": ["protocolVersion": 1, "connected": true,
                "sessions": [], "usage": ["readings": []],
                "claudeConfigDirectory": params?["claudeConfigDirectory"] ?? ""]]
        }
        server.start()
        var snapshots: [DaemonSnapshot] = []
        let directory = "/tmp/Claude Profile"
        let connection = DaemonConnection(socketPath: server.path,
            authority: DaemonAuthority(pid: getpid(), credential: String(repeating: "a", count: 64)), claudeConfigDirectory: directory,
            onClient: { _ in }, onStatus: { _ in }, onEvent: { if case .snapshot(let snapshot) = $0 { snapshots.append(snapshot) } })
        defer { connection.stop(); server.stop() }
        connection.start()
        await eventually { snapshots.count == 1 }
        await connection.refresh()
        await eventually { snapshots.count == 2 }
        let requests = server.received.filter { $0["method"] as? String == "workspace.snapshot" }
        #expect(requests.count == 2)
        for request in requests {
            #expect(request["method"] as? String == "workspace.snapshot")
            #expect((request["params"] as? [String: String])?["claudeConfigDirectory"] == directory)
        }
        #expect(snapshots.last?.claudeConfigDirectory == directory)
    }

    /// iTerm2 connected and its first read failed: only a later snapshot says when the tabs have been read.
    @Test func aSnapshotWithUnreadTabsIsAskedForAgainUntilTheyAreRead() async throws {
        let server = FakeSocketServer(path: "/tmp/aiterm-test-\(UUID().uuidString.prefix(8)).sock")
        let asked = Mutex(0)
        server.handler = { request in
            guard request["method"] as? String == "workspace.snapshot" else { return ["id": request["id"]!, "result": [:]] }
            let count = asked.withLock { $0 += 1; return $0 }
            return ["id": request["id"]!, "result": ["protocolVersion": 1, "connected": true, "tabsRead": count > 2,
                                                     "sessions": [], "usage": ["readings": []]]]
        }
        server.start()
        var read: [Bool?] = []
        let connection = DaemonConnection(socketPath: server.path,
            authority: DaemonAuthority(pid: getpid(), credential: String(repeating: "a", count: 64)),
            onClient: { _ in }, onStatus: { _ in }, onEvent: { if case .snapshot(let snapshot) = $0 { read.append(snapshot.tabsRead) } },
            rereadAfter: .milliseconds(10))
        defer { connection.stop(); server.stop() }
        connection.start()
        await eventually { read.count == 3 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(read == [false, false, true], "and no longer once they are")
    }

    @Test func anOlderHelperCannotSilentlyIgnoreTheClaudeDirectory() async throws {
        let server = try await PythonSocketServer.start(authenticates: true, script: """
import json,socket,sys
s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen()
c,_=s.accept()
with c:
 for line in c.makefile('rb'):
  message=json.loads(line)
  result={'protocolVersion':1,'connected':False,'sessions':[],'usage':{'readings':[]}}
  c.sendall((json.dumps({'id':message['id'],'result':result})+'\\n').encode())
""")
        var mismatch = false, attached = false
        let connection = DaemonConnection(socketPath: server.path, authority: server.authority, claudeConfigDirectory: "/tmp/Claude Profile",
                                          onClient: { if $0 != nil { attached = true } },
                                          onStatus: { if $0 == .helperMismatch { mismatch = true } }, onEvent: { _ in })
        defer { connection.stop(); server.stop() }
        connection.start()
        await eventually { mismatch || attached }
        #expect(mismatch)
        #expect(!attached)
    }
}

extension DaemonConnectionControllerTests {
    @Test func anExpiredLaunchCannotSendItsCredentialOnARetry() async throws {
        let server = FakeSocketServer(path: "/tmp/aiterm-test-\(UUID().uuidString.prefix(8)).sock")
        server.start()
        var refused = false, attached = false
        let connection = DaemonConnection(socketPath: server.path,
            authority: DaemonAuthority(pid: getpid(), credential: String(repeating: "a", count: 64)), isCurrent: { false },
            onClient: { if $0 != nil { attached = true } },
            onStatus: { if $0 == .helperUnreachable { refused = true } }, onEvent: { _ in }, backoff: { _ in 3600 })
        defer { connection.stop(); server.stop() }
        connection.start()
        await eventually { refused }
        #expect(!attached && server.received.isEmpty)
    }

    @Test func aReplacedListenerReceivesNeitherCredentialsNorManagementTraffic() async throws {
        let original = try await PythonSocketServer.start(script: """
import socket,sys,threading
s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen()
threading.Event().wait()
""")
        defer { original.stop() }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-peer-\(UUID().uuidString)")
        try FileManager.default.removeItem(atPath: original.path)
        let replacement = try await PythonSocketServer.start(script: """
import socket,sys
s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[2]);s.listen()
while True:
 c,_=s.accept()
 with c:
  data=c.recv(4096)
  with open(sys.argv[3],'a') as f: f.write(str(len(data))+'\\n')
""", arguments: [original.path, log.path])
        var attached = false, cookies = 0
        let connection = DaemonConnection(socketPath: original.path, authority: original.authority,
            onClient: { if $0 != nil { attached = true } }, onStatus: { _ in }, onEvent: { _ in },
            backoff: { _ in 3600 }, requestCookie: { cookies += 1; return .notRunning })
        defer {
            connection.stop(); replacement.stop()
            try? FileManager.default.removeItem(at: log)
        }
        connection.start()
        // A whole line: the listener's `open` creates the file before its `write` lands.
        await eventually { (try? String(contentsOf: log, encoding: .utf8))?.hasSuffix("\n") == true }
        #expect(try String(contentsOf: log, encoding: .utf8) == "0\n")
        #expect(!attached && cookies == 0)
    }
}
