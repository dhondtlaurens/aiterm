import Foundation

public extension AppState {
    /// The workspace with each task's conversations as its window's tabs show them now: every tab of the
    /// task in its window whose agent has named its conversation (`SessionInfo.conversationId`), in tab order
    /// — panes of one tab by session id — which is what reopening the window resumes. `only` limits it to
    /// those tasks; nil reads every one.
    ///
    /// A window replaces what was remembered only when every agent tab in it has named its conversation:
    /// a reopened window's agents start one by one, and the first to name its own must not shrink the list
    /// to itself before the others have. A tab closed by hand, its neighbours all named, does shrink it.
    /// A window that shows none leaves what was remembered too: a closed window's tabs are gone, a tab
    /// back at its shell names none, and a reopen must still find them. A windowless task keeps its own.
    /// An id no resume could use — empty, or read as a flag (`TaskConversation.isResumable`) — names none.
    /// A helper of the task (`TaskItem.isHelper`) is none of its tabs here.
    func rememberingConversations(from sessions: [SessionInfo], only: Set<UUID>? = nil) -> AppState {
        // A snapshot reads many windows. One session event reads just its
        // task, so scan the list directly and avoid indexing every window.
        let byWindow = only?.count == 1 ? nil : Dictionary(grouping: sessions, by: \.windowId)
        lazy var ownerCounts = windowOwnerCounts()
        var next = self
        for index in tasks.indices {
            let task = tasks[index]
            guard let window = task.windowId, only?.contains(task.id) ?? true else { continue }
            let candidates = byWindow.map { $0[window] ?? [] } ?? sessions
            let agentTabs = candidates.filter { tab in
                guard tab.windowId == window, tab.agent.agentKind != nil, !TaskItem.isHelper(tab) else { return false }
                // A terminal can also carry a task ID inherited from the window.
                // Neither a dual tag nor an unowned tab proves a task conversation.
                guard tab.terminalId == nil else { return false }
                if tab.taskId != nil { return tab.taskUUID == task.id }
                return ownerCounts[window] == 1
            }.sorted { ($0.tabIndex, $0.sessionId) < ($1.tabIndex, $1.sessionId) }
            let shown = agentTabs.compactMap { tab -> TaskConversation? in
                guard let agent = tab.agent.agentKind, let id = tab.conversationId, TaskConversation.isResumable(id) else { return nil }
                return TaskConversation(agent: agent, id: id)
            }
            if !shown.isEmpty, shown.count == agentTabs.count, shown != task.conversations {
                next.tasks[index].conversations = shown
            }
        }
        return next
    }

    private func windowOwnerCounts() -> [String: Int] {
        // A merged window can belong to multiple rows. Only an unambiguous
        // window can stand in for a missing task tag, even on a single-row update.
        var ownerCounts: [String: Int] = [:]
        for task in tasks {
            if let window = task.windowId { ownerCounts[window, default: 0] += 1 }
        }
        for terminal in terminals {
            if let window = terminal.windowId { ownerCounts[window, default: 0] += 1 }
        }
        if let window = operatorSession?.window { ownerCounts[window, default: 0] += 1 }
        return ownerCounts
    }
}

public extension TaskItem {
    /// Each remembered conversation's resume command, in tab order: what a restored window runs, the
    /// first in its own tab and each other in a tab of its own. One with no id is skipped, and so is
    /// one the CLI would read as a flag (`TaskConversation.isResumable`). The task's own agent resumes
    /// on the model and reasoning it was launched with; another — started in a tab by hand — on its
    /// defaults.
    var resumeCommands: [String] {
        conversations.filter { TaskConversation.isResumable($0.id) }.map { conversation in
            let launched = conversation.agent == agent
            return AgentCommand.resume(agent: conversation.agent, conversation: conversation.id,
                                       model: launched ? model : nil, reasoning: launched ? reasoning : nil)
        }
    }

    /// Each remembered conversation's resume command with its harness's per-session bundle prepared
    /// through `sessionBundles`. Prepares at most one bundle per agent; call off `@MainActor`.
    func resumeCommands(using sessionBundles: SessionBundleProvider) -> [String] {
        var prepared: [AgentKind: SessionBundle?] = [:]
        return conversations.filter { TaskConversation.isResumable($0.id) }.map { conversation in
            let bundle: SessionBundle?
            if let cached = prepared[conversation.agent] {
                bundle = cached
            } else {
                let built = sessionBundles.prepare(for: conversation.agent)
                prepared[conversation.agent] = built
                bundle = built
            }
            let launched = conversation.agent == agent
            return AgentCommand.resume(agent: conversation.agent, conversation: conversation.id,
                                       model: launched ? model : nil, reasoning: launched ? reasoning : nil,
                                       sessionBundle: bundle)
        }
    }
}
