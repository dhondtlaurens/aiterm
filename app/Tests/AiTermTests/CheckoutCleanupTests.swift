import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

@MainActor @Suite(.blocking) struct CheckoutCleanupControllerTests {
    @Test func anOwnershipRefusalDoesNotPruneTheMissingCheckoutsGitRecord() async throws {
        let fixture = try await TaskFixture(windowOpen: true, pollInterval: .seconds(3600))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(RecordingDaemon(failing: ["window.close": .notOwned]))
        try FileManager.default.removeItem(atPath: fixture.task.worktreePath)
        let before = try fixture.git.run(["worktree", "list", "--porcelain"], in: fixture.repo.path)
        await controller.checkouts.refresh().value
        await eventually { controller.work.operation(onTask: fixture.task.id) == nil }
        let after = try fixture.git.run(["worktree", "list", "--porcelain"], in: fixture.repo.path)
        #expect(after == before)
        #expect(controller.state.task(id: fixture.task.id)?.windowId == "alive")
        #expect(controller.teardown.state(of: fixture.task.id) == .stopped(note: "Not closed: window holds other work"))
    }

    @Test(arguments: [false, true])
    func ownershipRefusalSettlesUntilTheTargetsChange(visibleToApp: Bool) async throws {
        let fixture = try await TaskFixture(windowOpen: true, pollInterval: .seconds(3600))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(failing: visibleToApp ? [:] : ["window.close": .notOwned])
        controller.helper.setDaemonClient(server)
        let own = SessionInfo.stub("own", window: "alive", task: fixture.task)
        controller.live.sessions = visibleToApp ? [own, .make("plain", window: "alive")] : [own]
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        for _ in 0..<3 {
            await controller.checkouts.refresh().value
            await eventually { controller.work.operation(onTask: fixture.task.id) == nil }
        }
        #expect(server.requests("window.close").count == (visibleToApp ? 0 : 1))
        #expect(controller.state.task(id: fixture.task.id)?.windowId == "alive")
        #expect(controller.teardown.state(of: fixture.task.id) == .stopped(note: "Not closed: window holds other work"))
        #expect(controller.issue?.reason?.contains("other work") == true)
        server.failing = [:]
        controller.live.sessions = [.stub("changed", window: "alive", task: fixture.task)]
        await controller.checkouts.refresh().value
        await eventually { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(controller.state.tasks.isEmpty)
    }

    /// A Cmd+T tab published before its tag landed gets the close refused `not_owned`, and the tag landing changes
    /// nothing the app sees of the window. The refused cleanup is tried again once a wait is over, each wait longer
    /// than the last, rather than only when the window's sessions change; between waits nothing is sent.
    @Test func aRefusedCleanupRetriesOnABackoffWhenNothingVisibleChanges() async throws {
        let fixture = try await TaskFixture(windowOpen: true, pollInterval: .seconds(3600))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, clock = TestClock(), id = fixture.task.id
        // The controller's own teardown reads the wall clock; this one, which takes over the checkout passes, reads
        // the test's.
        let teardown = TaskTeardown(workspace: controller.workspace, work: controller.work, workflow: TaskWorkflow(git: fixture.git),
                                    notices: controller.notices, prompter: controller.prompter, checkouts: controller.checkouts,
                                    live: controller.live, daemon: { controller.helper.daemon }, now: { clock.now })
        let server = RecordingDaemon(failing: ["window.close": .notOwned])
        controller.helper.setDaemonClient(server)
        controller.live.sessions = [.stub("own", window: "alive", task: fixture.task)]
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        func pass() async {
            await controller.checkouts.refresh().value
            await eventually { controller.work.operation(onTask: id) == nil }
        }
        let first = TaskTeardown.refusedCleanupRetry.first

        for _ in 0..<3 { await pass() }
        #expect(server.requests("window.close").count == 1, "no tight loop while the wait runs")
        #expect(teardown.state(of: id) == .stopped(note: "Not closed: window holds other work"))
        clock.advance(by: first - 1)
        await pass()
        #expect(server.requests("window.close").count == 1)
        clock.advance(by: 1)
        await pass(); await pass()
        #expect(server.requests("window.close").count == 2, "tried again once, after the first wait")
        clock.advance(by: first)
        await pass()
        #expect(server.requests("window.close").count == 2, "the second wait is longer than the first")

        server.failing = [:]   // the tab's tag lands
        clock.advance(by: TaskTeardown.refusedCleanupRetry.longest)
        await pass()
        await eventually(describing: "the task closed") { controller.state.tasks.isEmpty }
        #expect(server.requests("window.close").count == 3)
        withExtendedLifetime(teardown) {}
    }

    /// Remove asks before deleting a folder git no longer lists: it may hold files AiTerm did not
    /// make. Keep, the default and ⎋, keeps it and the task.
    @Test(arguments: ["Keep", "Delete Folder", "↩", "⎋"])
    func removingAnUnknownFolderKeepsItUnlessExplicitlyConfirmed(answer: String) async throws {
        let prompt = ScriptedPrompter(answering: ["Remove", answer])
        let fixture = try await TaskFixture(windowOpen: false, prompter: prompt, pollInterval: .seconds(3600))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        try FileManager.default.createDirectory(atPath: fixture.task.worktreePath, withIntermediateDirectories: true)
        let file = URL(fileURLWithPath: fixture.task.worktreePath).appendingPathComponent("unknown")
        try Data("keep me".utf8).write(to: file)
        try await fixture.controller.teardown.remove(fixture.task, consent: .ask)
        #expect(FileManager.default.fileExists(atPath: file.path) == (answer != "Delete Folder"))
        #expect((fixture.controller.state.task(id: fixture.task.id) != nil) == (answer != "Delete Folder"))
        #expect(prompt.asked.last?.buttons == ["Keep", "Delete Folder"])
    }

    /// A checkout removed outside AiTerm while its window is open: the row and its badge stay until
    /// the window closes. (AiTerm's own Remove closes the window first; see below.)
    @Test(arguments: [false, true])
    func diffRemainsUntilRemovalCompletesOrFails(closeFails: Bool) async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let changedFile = URL(fileURLWithPath: fixture.task.worktreePath).appendingPathComponent("change.txt")
        try "one\n".write(to: changedFile, atomically: true, encoding: .utf8)
        try fixture.git.run(["add", "change.txt"], in: fixture.task.worktreePath)
        try fixture.git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "change"], in: fixture.task.worktreePath)
        await controller.checkouts.refresh().value
        let diff = try #require(controller.checkouts.diffByTask[fixture.task.id])
        #expect(diff == DiffStat(added: 1, removed: 0))

        let server = RecordingDaemon(failing: closeFails ? ["window.close": "temporary_failure"] : [:], holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        controller.checkouts.refresh()
        await eventually { controller.checkouts.missingCheckouts.contains(fixture.task.id) && !server.closedWindowIds.isEmpty }
        #expect(controller.state.tasks == [fixture.task])
        #expect(controller.checkouts.diffByTask[fixture.task.id] == diff)

        // A later scan cannot confirm deletion while the worktree parent is temporarily offline.
        // The window close is still in flight, so the badge must remain unchanged.
        let parent = URL(fileURLWithPath: fixture.task.worktreePath).deletingLastPathComponent()
        let offlineParent = fixture.root.appendingPathComponent("offline-worktrees")
        try FileManager.default.moveItem(at: parent, to: offlineParent)
        defer { try? FileManager.default.moveItem(at: offlineParent, to: parent) }
        await controller.checkouts.refresh().value
        #expect(controller.state.tasks == [fixture.task])
        #expect(controller.checkouts.diffByTask[fixture.task.id] == diff)
        try FileManager.default.moveItem(at: offlineParent, to: parent)

        server.release()
        await eventually { closeFails ? controller.checkouts.diffByTask[fixture.task.id] == nil : controller.state.tasks.isEmpty }
        if closeFails {
            #expect(controller.state.tasks == [fixture.task])
            #expect(controller.checkouts.diffByTask[fixture.task.id] == nil)
        } else {
            #expect(controller.state.tasks.isEmpty)
        }
    }

    /// Remove closes the task's window before git deletes anything: a process still running there —
    /// a dev server's watcher — writes files back into a checkout being deleted, and git then gives
    /// up halfway. The row stays until the removal is done.
    @Test func removingATaskClosesItsWindowBeforeDeletingItsWorktree() async throws {
        let prompter = ScriptedPrompter(answering: "Remove")
        let fixture = try await TaskFixture(windowOpen: true, prompter: prompter)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)

        let removal = Task { try? await controller.teardown.remove(fixture.task, consent: .ask) }
        try await server.received("window.close")
        #expect(prompter.asked.map(\.buttons) == [["Remove", "Cancel"]], "the menu's Remove offers no Archive")
        try #require(server.closedWindowIds == ["alive"])
        #expect(FileManager.default.fileExists(atPath: fixture.task.worktreePath), "nothing is deleted while the window is open")
        // The window's own `window.closed` finds the row windowless already: it stays while the removal runs.
        controller.windows.windowGone("alive")
        #expect(controller.state.tasks.map(\.id) == [fixture.task.id])
        #expect(controller.state.tasks.map(\.windowId) == [nil], "windowless before the close was sent")

        server.release()
        await removal.value
        #expect(controller.state.tasks.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.task.worktreePath))
        #expect(server.closedWindowIds == ["alive"], "closed once")
        #expect(controller.issue == nil)
        #expect(controller.toastState.toast?.message == "Task removed.")
    }

    /// The row's going is saved before "Task removed." says so: a removal whose save fails says
    /// nothing of the kind, and the workspace locks with the save's error instead.
    @Test func aRemovalWhoseSaveFailsDoesNotSayItWasRemoved() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)

        let removal = Task { try? await controller.teardown.remove(fixture.task, consent: .ask) }
        try await server.received("window.close")
        // Saving breaks while the window closes: a directory stands where the backup goes. The save the teardown's
        // change asked for is made first, so none can write the backup between its removal and the directory.
        controller.workspace.flush()
        let backup = controller.workspace.file.backupURL
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        server.release()
        await removal.value

        #expect(controller.state.tasks.isEmpty)
        #expect(controller.persistenceError != nil)
        #expect(controller.toastState.toast == nil)
    }

    /// A window that will not close keeps its worktree: nothing was deleted, so nothing is half done.
    @Test func aWindowThatWillNotCloseKeepsTheWorktree() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(failing: ["window.close": "temporary_failure"])
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(server)

        try await controller.teardown.remove(fixture.task, consent: .ask)

        #expect(server.closedWindowIds == ["alive"])
        #expect(FileManager.default.fileExists(atPath: fixture.task.worktreePath + "/.git"))
        #expect(controller.state.tasks == [fixture.task], "the row keeps its window")
        #expect(controller.issue == OperationIssue(
            title: "Couldn’t remove the task.", reason: "Its iTerm2 window did not close, so nothing was deleted. AiTerm’s helper ran into a problem.",
            subject: fixture.task.id))
    }

    /// Unsaved work is asked about before the window closes, so keeping the task leaves the agent
    /// running in it. Keep Task is the default and the safe choice both: ↩ (the Keep Task button
    /// itself, to the controller) and ⎋ keep it, and the button that deletes is the plain grey one
    /// beside it.
    @Test func returnAndEscapeBothKeepATaskWithUnsavedWork() async throws {
        for key in ["↩", "⎋"] {
            let prompter = ScriptedPrompter(answering: "Remove", key)
            let fixture = try await TaskFixture(windowOpen: true, prompter: prompter)
            defer { fixture.cleanUp() }
            let controller = fixture.controller
            let server = RecordingDaemon()
            defer { controller.shutdown() }
            controller.helper.setDaemonClient(server)
            try "draft\n".write(toFile: fixture.task.worktreePath + "/notes.txt", atomically: true, encoding: .utf8)

            try await controller.teardown.remove(fixture.task, consent: .ask)

            let asked = try #require(prompter.asked.last)
            #expect(asked.buttons == ["Keep Task", "Delete Changes and Remove"])
            // ↩ and ⎋ answer by position, so the prompter never checks that Keep Task can be pressed.
            #expect(!asked.unavailable.contains("Keep Task"), "Keep Task can be pressed")
            #expect(!asked.defaultDeletes)
            #expect(server.closedWindowIds.isEmpty, "\(key) keeps the task")
            #expect(FileManager.default.fileExists(atPath: fixture.task.worktreePath + "/notes.txt"))
            #expect(controller.state.tasks == [fixture.task])
        }
    }

    /// Deleting the unsaved work closes the window first too, once the question is answered.
    @Test func deletingUnsavedWorkClosesTheWindowBeforeTheWorktree() async throws {
        let prompter = ScriptedPrompter(answering: "Remove", "Delete Changes and Remove")
        let fixture = try await TaskFixture(windowOpen: true, prompter: prompter)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)
        try "draft\n".write(toFile: fixture.task.worktreePath + "/notes.txt", atomically: true, encoding: .utf8)

        let removal = Task { try? await controller.teardown.remove(fixture.task, consent: .ask) }
        try await server.received("window.close")
        #expect(FileManager.default.fileExists(atPath: fixture.task.worktreePath + "/notes.txt"))

        server.release()
        await removal.value
        #expect(prompter.asked.map(\.message).last == "The worktree has uncommitted changes")
        #expect(controller.state.tasks.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.task.worktreePath))
    }

    /// A snapshot landing while the removal closes the window — the helper re-attaching — may hand the
    /// row its closing window for a moment; its `window.closed` clears it again, and the removal ends.
    @Test func aSnapshotDuringTheCloseDoesNotStopTheRemoval() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)

        let removal = Task { try? await controller.teardown.remove(fixture.task, consent: .ask) }
        try await server.received("window.close")
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true,
                                                          sessions: [SessionInfo.stub(window: "alive", task: fixture.task)], usage: .empty)))
        controller.windows.windowGone("alive")
        #expect(controller.state.tasks.map(\.id) == [fixture.task.id])

        server.release()
        await removal.value
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.issue == nil)
    }

    /// Unsaved work written once the check has passed is only found after the window has gone. Kept
    /// then, the task is a task again, without a window until it is chosen.
    @Test func keepingATaskWhoseWindowAlreadyClosedLeavesItWithoutAWindow() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove", "Keep Task"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true,
                                                          sessions: [SessionInfo.stub(window: "alive", task: fixture.task)],
                                                          usage: .empty)))

        let removal = Task { try? await controller.teardown.remove(fixture.task, consent: .ask) }
        try await server.received("window.close")
        try "late\n".write(toFile: fixture.task.worktreePath + "/late.txt", atomically: true, encoding: .utf8)
        server.release()
        await removal.value
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [], usage: .empty)))

        #expect(FileManager.default.fileExists(atPath: fixture.task.worktreePath + "/late.txt"))
        #expect(controller.state.tasks.map(\.id) == [fixture.task.id])
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil, "nothing half done: no note")
        #expect(controller.issue == nil)
        #expect(server.requests("window.createTask").isEmpty)
        #expect(controller.state.task(id: fixture.task.id)?.windowId == nil)
    }

    /// The cleanup's own close is announced as `window.closed` before the daemon answers it, which now
    /// leaves the row windowless rather than gone: the row is still that close's to forget.
    @Test func aCleanupWhoseWindowsCloseArrivesFirstStillForgetsTheTask() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)

        controller.checkouts.refresh()
        try await server.received("window.close")
        controller.windows.windowGone("alive")
        #expect(controller.state.tasks.map(\.windowId) == [nil], "windowless while the close is answered")
        server.release()

        await eventually(describing: "the task forgotten") { controller.state.tasks.isEmpty }
        #expect(controller.toastState.toast?.message == "Task closed because its worktree was removed.")
    }

    /// A checkout deleted outside AiTerm keeps git's record of it, locked as a task's, and git then
    /// refuses that folder and that branch to every later worktree. The cleanup that closes the task
    /// clears the record too.
    @Test func theCleanupForgetsGitsLockedRecordOfADeletedCheckout() async throws {
        let fixture = try await TaskFixture(windowOpen: false, pollInterval: .seconds(3600))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, path = fixture.task.worktreePath
        try fixture.git.run(["worktree", "lock", "--reason", Worktree.taskLockReason, path], in: fixture.repo.path)
        try FileManager.default.removeItem(atPath: path)

        controller.teardown.forgetRemovedCheckouts([fixture.task])
        let git = fixture.git, repo = fixture.repo.path
        await eventually(describing: "the task and git's record of its checkout gone") {
            controller.state.tasks.isEmpty && (try? git.run(["worktree", "list", "--porcelain"], in: repo))?.contains(path) == false
        }
        #expect(controller.state.tasks.isEmpty)
        #expect(!(try fixture.git.run(["worktree", "list", "--porcelain"], in: fixture.repo.path)).contains(path))
        #expect(throws: Never.self) { try fixture.git.run(["worktree", "add", "-q", path, fixture.task.branch], in: fixture.repo.path) }
    }

    /// Remove owns the task while its unsaved-work question is up. The checkout cleanup leaves
    /// its window and row alone until that operation ends.
    @Test func checkoutCleanupLeavesATaskAloneWhileRemoveIsInProgress() async throws {
        let prompter = ScriptedPrompter(answering: "Remove", "Keep Task")
        let fixture = try await TaskFixture(windowOpen: true, prompter: prompter, pollInterval: .seconds(3600))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        try "draft\n".write(toFile: fixture.task.worktreePath + "/notes.txt", atomically: true, encoding: .utf8)
        prompter.whileAsking = { prompt in
            guard prompt.buttons.contains("Keep Task") else { return }
            #expect(controller.teardown.state(of: fixture.task.id) == .removing)
            controller.teardown.forgetRemovedCheckouts([fixture.task])
            #expect(server.closedWindowIds.isEmpty)
            #expect(controller.state.tasks == [fixture.task])
            #expect(controller.teardown.state(of: fixture.task.id) == .removing)
        }
        defer { prompter.whileAsking = nil }

        try await controller.teardown.remove(fixture.task, consent: .ask)

        #expect(prompter.asked.count == 2)
        #expect(server.closedWindowIds.isEmpty)
        #expect(controller.state.tasks == [fixture.task])
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
    }

    @Test func deletedCheckoutKeepsWindowIdentityWhileDaemonIsUnavailable() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        controller.checkouts.refresh()
        await eventually { controller.checkouts.projectBranch[fixture.project.id] != nil }
        #expect(controller.state.tasks == [fixture.task])
        #expect(try controller.savedWorkspace().tasks == [fixture.task])
        let server = RecordingDaemon()
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(server)
        await eventually { controller.state.tasks.isEmpty }
        #expect(controller.state.tasks.isEmpty)
        #expect(server.closedWindowIds == ["alive"])
    }

    @Test(arguments: [SessionState.working, .needsInput])
    func aRemovedTaskWaitsForItsTurnToEnd(active: SessionState) async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon()
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(server)
        let windowId = try #require(fixture.task.windowId)
        controller.live.sessions = [SessionInfo.stub("s1", window: windowId, task: fixture.task, state: active)]

        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        await controller.checkouts.refresh().value
        // A close would have marked the row closing within the pass.
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
        #expect(controller.state.tasks == [fixture.task])

        controller.live.sessions[0].state = .done
        await controller.checkouts.refresh().value
        await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(server.closedWindowIds == [windowId])
        #expect(controller.state.tasks.isEmpty)
    }

    @Test func aRemovedTaskWaitsForBackgroundWorkAndDeferredDaemonClose() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon()
        server.deferClose = true
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(server)
        let windowId = try #require(fixture.task.windowId)
        var holding = SessionInfo.stub("s1", window: windowId, task: fixture.task, state: .done)
        holding.work = [WorkItem(kind: .shell, text: "sleep 30", holdsTurn: true)]
        controller.live.sessions = [holding]

        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        await controller.checkouts.refresh().value
        #expect(server.requests("window.close").isEmpty)
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
        #expect(controller.state.tasks == [fixture.task])

        // Once Swift sees idle, a daemon defer (e.g. hold appeared after Swift's snapshot or uncorroborated agy) keeps the task intact without marking it stuck.
        controller.live.sessions[0].work = []
        await controller.checkouts.refresh().value
        await eventually(describing: "the deferred close ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(server.requests("window.close").count == 1)
        #expect(server.requests("window.close").first?.params["requireIdle"] as? Bool == true)
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
        #expect(controller.state.tasks == [fixture.task])

        server.deferClose = false
        await controller.checkouts.refresh().value
        await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(server.closedWindowIds == [windowId, windowId])
        #expect(controller.state.tasks.isEmpty)
    }

    /// Another row's tab dragged into the window: closing it would end that row's work, so each pass leaves the row
    /// with its windows intact and a clear blocked reason. Once that tab has left, the next pass
    /// closes it as ever.
    @Test func aRemovedTaskWhoseWindowHoldsAnotherRowsTabWaitsForThatTabToLeave() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon()
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(server)
        let windowId = try #require(fixture.task.windowId)
        let own = SessionInfo.stub("s1", window: windowId, task: fixture.task)
        controller.live.sessions = [own, .make("other", window: windowId, task: UUID(), agent: .shell, state: .idle)]

        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        for _ in 0..<2 {
            await controller.checkouts.refresh().value
            // A close the pass began would be over by now.
            await eventually(describing: "no closing under way") { controller.work.operation(onTask: fixture.task.id) == nil }
            #expect(controller.teardown.leaving.isEmpty)
            #expect(controller.teardown.state(of: fixture.task.id) == .stopped(note: "Not closed: window holds other work"))
            #expect(controller.checkouts.missingCheckouts.contains(fixture.task.id))
            #expect(controller.state.tasks == [fixture.task])
            #expect(server.closedWindowIds.isEmpty)
            #expect(controller.toastState.toast == nil)
        }

        controller.live.sessions = [own]
        await controller.checkouts.refresh().value
        await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(server.closedWindowIds == [windowId])
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.toastState.toast?.message == "Task closed because its worktree was removed.")
    }

    /// A tab of the task dragged into another window goes with the task: the close closes that window after the row's
    /// own. While that window also holds a plain tab, it holds other work, and the close waits as for the row's own.
    @Test func aRemovedTasksTabDraggedIntoAnotherWindowClosesWithIt() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon()
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(server)
        let windowId = try #require(fixture.task.windowId)
        let own = SessionInfo.stub("s1", window: windowId, task: fixture.task)
        let dragged = SessionInfo.stub("s2", window: "dragged", task: fixture.task)
        controller.live.sessions = [own, dragged, .make("plain", window: "dragged", agent: .shell, state: .idle)]

        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        await controller.checkouts.refresh().value
        await eventually(describing: "no closing under way") { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(controller.state.tasks == [fixture.task])
        #expect(server.closedWindowIds.isEmpty)

        controller.live.sessions = [own, dragged]
        await controller.checkouts.refresh().value
        await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        #expect(server.closedWindowIds == [windowId, "dragged"])
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.toastState.toast?.message == "Task closed because its worktree was removed.")
    }

    /// A close iTerm2 refuses is retried by the next pass, and the row says "Closing…" throughout
    /// rather than flickering back to "Worktree missing" between tries.
    @Test(arguments: ["temporary_failure", .notFound] as [DaemonError.Code])
    func checkoutCleanupRetriesFailedWindowCloseAndAcceptsAlreadyClosedWindow(errorCode: DaemonError.Code) async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        let server = RecordingDaemon(failing: ["window.close": errorCode])
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        await controller.checkouts.refresh().value
        await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        try #require(server.closedWindowIds == ["alive"])
        if errorCode != .notFound {
            #expect(controller.state.tasks == [fixture.task])
            #expect(try controller.savedWorkspace().tasks == [fixture.task])
            #expect(controller.teardown.leaving == [fixture.task.id] && controller.teardown.state(of: fixture.task.id) == .closing)
            server.failing = [:]
            await controller.checkouts.refresh().value
            await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        }
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
        #expect(try controller.savedWorkspace().tasks.isEmpty)
        #expect(server.closedWindowIds == (errorCode != .notFound ? ["alive", "alive"] : ["alive"]))
    }

    /// Closing stops once the checkout comes back: the row is only missing no more.
    @Test func aCheckoutThatComesBackStopsClosing() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        let server = RecordingDaemon(failing: ["window.close": "temporary_failure"])
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let parent = URL(fileURLWithPath: fixture.task.worktreePath).deletingLastPathComponent()
        let aside = fixture.root.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: URL(fileURLWithPath: fixture.task.worktreePath), to: aside)
        await controller.checkouts.refresh().value
        await eventually(describing: "the closing ended") { controller.work.operation(onTask: fixture.task.id) == nil }
        try #require(controller.teardown.leaving == [fixture.task.id] && controller.teardown.state(of: fixture.task.id) == .closing)

        try FileManager.default.moveItem(at: aside, to: parent.appendingPathComponent("work"))
        await controller.checkouts.refresh().value

        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
        #expect(controller.state.tasks == [fixture.task])
    }

    @Test func checkoutMonitorDetectsDeletionWithoutSessionChangesAndStopsOnShutdown() async throws {
        let fixture = try await TaskFixture(windowOpen: true, pollInterval: .milliseconds(10))
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        controller.checkouts.startMonitoring()
        controller.checkouts.startMonitoring() // Must not create a second poll lifetime.
        await eventually { controller.checkouts.projectBranch[fixture.project.id] != nil }
        try #require(controller.checkouts.projectBranch[fixture.project.id] == "main")
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        // Deliver no events and call no refresh: the production timer must find it.
        await eventually { controller.state.tasks.isEmpty }
        #expect(controller.state.tasks.isEmpty)
        #expect(server.closedWindowIds == ["alive"])
        // The removal's trailing branch refresh, and the poll's own pass, finish before a task is restored.
        await controller.checkouts.refreshTask?.value
        controller.shutdown()
        controller.workspace.mutate { $0.tasks = [fixture.task] }
        // Absence: ten poll intervals, in which a poll that outlived shutdown would have run.
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.state.tasks == [fixture.task])
    }

    @Test(arguments: [false, true])
    func filesystemRefreshRemovesDeletedCheckoutWithoutHook(windowOpen: Bool) async throws {
        let fixture = try await TaskFixture(windowOpen: windowOpen)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        controller.focus.browse(.task(fixture.task.id))
        // Exercise actual Git removal. No hook or synthetic removal event is delivered.
        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        controller.checkouts.refresh()
        await eventually { controller.state.tasks.isEmpty }
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.focus.selectedTaskId == nil)
        #expect(try controller.savedWorkspace().tasks.isEmpty)
        #expect(!controller.checkouts.missingCheckouts.contains(fixture.task.id))
        #expect(server.closedWindowIds == (windowOpen ? ["alive"] : []))
        // Observing removal must never delete the remaining branch.
        #expect(try fixture.git.run(["rev-parse", "--verify", "feat/work"], in: fixture.repo.path).isEmpty == false)
    }

    @Test(arguments: ["existing", "project-unavailable", "parent-unavailable", "permission-denied"])
    func filesystemRefreshRetainsUnconfirmedDeletion(scenario: String) async throws {
        // No window: a disconnected daemon must not mask a broken filesystem guard.
        let fixture = try await TaskFixture(windowOpen: false)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let parent = fixture.repo.appendingPathComponent(".worktrees")
        switch scenario {
        case "project-unavailable":
            try FileManager.default.moveItem(at: fixture.repo, to: fixture.root.appendingPathComponent("offline"))
        case "parent-unavailable":
            try FileManager.default.moveItem(at: parent, to: fixture.repo.appendingPathComponent("offline"))
        case "permission-denied":
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: parent.path)
        default: break
        }
        defer { if scenario == "permission-denied" { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) } }
        // A missing session cwd is not evidence that the saved checkout was removed.
        controller.live.sessions = [SessionInfo.make(window: "alive", task: fixture.task.id, agent: .codex,
            cwd: fixture.task.worktreePath + "/deleted-subdirectory")]
        controller.checkouts.refresh()
        await eventually { controller.checkouts.projectBranch[fixture.project.id] != nil || !controller.checkouts.missingCheckouts.isEmpty }
        // A checkout read missing changes no row's window: the tab here came with no session event.
        #expect(controller.state.tasks == [fixture.task])
        #expect(try controller.savedWorkspace().tasks == [fixture.task])
    }
}

extension RecordingDaemon {
    /// The windows the controller asked to close, in order.
    var closedWindowIds: [String] {
        requests("window.close").flatMap { request in
            if let id = request.params["windowId"] as? String { return [id] }
            return request.params["windowIds"] as? [String] ?? []
        }
    }
}

/// What a task row shows while it is being removed, and once the removal stops: the row says it is
/// going for as long as it is, and a removal that stops says why on the row it left.
extension CheckoutCleanupControllerTests {
    @Test func aRemovalShowsOnItsRowUntilTheRowGoes() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)

        let removal = Task { try? await controller.teardown.remove(fixture.task, consent: .ask) }
        try await server.received("window.close")
        #expect(controller.teardown.leaving == [fixture.task.id] && controller.teardown.state(of: fixture.task.id) == .removing)

        server.release()
        await removal.value
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
    }

    @Test func aWindowThatWillNotCloseSaysSoOnTheRow() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(RecordingDaemon(failing: ["window.close": "temporary_failure"]))

        try await controller.teardown.remove(fixture.task, consent: .ask)

        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == .stopped(note: "Not removed: its window did not close"))
        #expect(controller.issue?.subject == fixture.task.id)
    }

    @Test func keepingATaskWithUnsavedWorkEndsItsRemoval() async throws {
        let fixture = try await TaskFixture(windowOpen: true, prompter: ScriptedPrompter(answering: "Remove", "Keep Task"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        defer { controller.shutdown() }
        controller.helper.setDaemonClient(RecordingDaemon())
        try "draft\n".write(toFile: fixture.task.worktreePath + "/notes.txt", atomically: true, encoding: .utf8)

        try await controller.teardown.remove(fixture.task, consent: .ask)

        #expect(controller.state.tasks == [fixture.task])
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
        #expect(controller.issue == nil, "keeping it was the person's answer; there is nothing to explain")
    }

    /// A checkout deleted outside AiTerm: its row says it is closing while its window closes.
    @Test func aCheckoutDeletedElsewhereShowsClosingWhileItsWindowCloses() async throws {
        let fixture = try await TaskFixture(windowOpen: true)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(holding: "window.close")
        defer { server.release(); controller.shutdown() }
        controller.helper.setDaemonClient(server)

        try fixture.git.run(["worktree", "remove", fixture.task.worktreePath], in: fixture.repo.path)
        controller.checkouts.refresh()
        try await server.received("window.close")
        #expect(controller.teardown.leaving == [fixture.task.id] && controller.teardown.state(of: fixture.task.id) == .closing)

        server.release()
        await eventually { controller.state.tasks.isEmpty }
        #expect(controller.state.tasks.isEmpty)
        #expect(controller.teardown.leaving.isEmpty && controller.teardown.state(of: fixture.task.id) == nil)
    }
}
