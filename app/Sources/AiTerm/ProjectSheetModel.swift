import Foundation
import AiTermCore

/// One of a project form's SSH connections: what is saved, and a password typed for it. A connection that already
/// has a saved password shows an empty field, and keeps that password unless one is typed.
struct ConnectionDraft: Identifiable, Equatable {
    var id: UUID
    var name: String
    var host: String
    var auth: SSHConnection.Auth
    var password = ""
    /// Whether a password was saved for it before this form opened.
    let hasSavedPassword: Bool

    init(_ connection: SSHConnection) {
        id = connection.id; name = connection.name; host = connection.host; auth = connection.auth
        hasSavedPassword = connection.auth == .password
    }

    init(host: String) {
        id = UUID(); name = ""; self.host = host; auth = .config; hasSavedPassword = false
    }

    var connection: SSHConnection {
        SSHConnection(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), host: host, auth: auth)
    }
}

/// What Save hands its project: the Jira projects, the SSH connections, the passwords typed for them, and whether a
/// new project imports its worktrees.
struct ProjectSave {
    var linked: [JiraProjectRef]
    var connections: [SSHConnection]
    var passwords: [UUID: String]
    var imports: Bool
}

@MainActor @Observable final class ProjectSheetModel {
    nonisolated let id = UUID()
    let editing: Bool
    /// Its only one: here for what every form of the panes is asked.
    var step = 1
    private(set) var preparation: ProjectPreparation
    var linked: [JiraProjectRef]
    /// What is typed in the Jira projects' search and not picked.
    var jiraQuery = ""
    var importWorktrees: Bool
    var connections: [ConnectionDraft]
    /// The `Host` aliases of `~/.ssh/config`, once read.
    private(set) var hosts: [String] = []
    private(set) var projects: [JiraProjectRef] = []
    private(set) var loading = true
    private(set) var loadingError: String?
    @ObservationIgnored private var loads = 0
    private(set) var error: String?
    private(set) var saving = false
    private(set) var preparing = false
    private let git: any GitRunning
    private let canChange: @MainActor () -> Bool
    private let inspect: @MainActor (String) async throws -> ProjectPreparation
    private let choose: @MainActor () async -> URL?
    private let load: @MainActor () async throws -> [JiraProjectRef]
    private let loadHosts: @MainActor () async -> [String]
    private let commit: @MainActor (ProjectPreparation, ProjectSave) async throws -> Void

    init(preparation: ProjectPreparation, editing: Bool, git: any GitRunning, canChange: @escaping @MainActor () -> Bool,
         inspect: @escaping @MainActor (String) async throws -> ProjectPreparation,
         chooseFolder: @escaping @MainActor () async -> URL?, loadProjects: @escaping @MainActor () async throws -> [JiraProjectRef],
         loadHosts: @escaping @MainActor () async -> [String] = { [] },
         commit: @escaping @MainActor (ProjectPreparation, ProjectSave) async throws -> Void) {
        self.preparation = preparation; self.editing = editing; self.canChange = canChange
        self.git = git
        self.inspect = inspect; self.choose = chooseFolder; self.load = loadProjects; self.loadHosts = loadHosts; self.commit = commit
        linked = preparation.project.jiraProjects
        connections = preparation.project.sshConnections.map(ConnectionDraft.init)
        importWorktrees = preparation.canImport
    }
    var canSave: Bool { canChange() && !saving && !preparing && connectionIssue == nil }
    /// Whether anything was picked or typed in it: the folder alone, chosen before it opened, is not.
    var isEdited: Bool {
        linked != preparation.project.jiraProjects || importWorktrees != preparation.canImport
            || connections != preparation.project.sshConnections.map(ConnectionDraft.init)
            || !jiraQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var title: String { editing ? "Edit \(preparation.project.name)" : "Add project" }
    var closing: String {
        if editing { return "Saves the Jira projects and SSH connections of \(preparation.project.name). Its folder, name and tasks stay as they are." }
        let count = importWorktrees && preparation.canImport ? preparation.worktrees.count : 0
        let imports = count == 0 ? "" : count == 1 ? ", with its existing worktree as a task" : ", with \(count) existing worktrees as tasks"
        return "Adds \(preparation.project.name) under Projects\(imports). Nothing in the folder changes."
    }
    func matches(_ query: String) -> [JiraProjectRef] { JiraProjectSearch.rank(projects, query: query, excluding: linked) }
    func loadDefaultBranchName() async {
        guard editing else { return }
        let git = git, path = preparation.project.path
        do {
            let name = try await BackgroundWork.run { try Repository(path, git: git).detectDefaultBranch() }
            guard !Task.isCancelled else { return }
            preparation.defaultBranch = name
        } catch {}
    }
    func chooseFolder() async {
        guard let url = await choose(), !Task.isCancelled else { return }
        preparing = true; error = nil; defer { preparing = false }
        do {
            let found = try await inspect(url.path)
            guard !Task.isCancelled else { return }
            preparation = found; importWorktrees = found.canImport
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
    /// Read as the form is drawn and once other accounts are saved; the latest read counts. One that fails leaves no
    /// projects of an account that may be gone to pick from.
    func loadProjects() async {
        loads += 1
        let load = loads
        do {
            let values = try await self.load()
            guard !Task.isCancelled, load == loads else { return }
            projects = values; loadingError = nil
        } catch {
            guard !Task.isCancelled, load == loads else { return }
            projects = []; loadingError = error.localizedDescription
        }
        loading = false
    }
    func save() async -> Bool {
        guard canSave else { return false }
        saving = true; error = nil; defer { saving = false }
        let passwords = Dictionary(uniqueKeysWithValues: connections.filter { $0.auth == .password && !$0.password.isEmpty }
            .map { ($0.id, $0.password) })
        let save = ProjectSave(linked: linked.linkedOnce, connections: connections.map(\.connection), passwords: passwords,
                               imports: !editing && importWorktrees && preparation.canImport)
        do { try await commit(preparation, save); return true }
        catch { self.error = error.localizedDescription; return false }
    }

    // -- SSH connections ------------------------------------------------------------------------
    func loadConnectionHosts() async {
        let found = await loadHosts()
        guard !Task.isCancelled else { return }
        hosts = found
    }

    /// The hosts a connection's row offers: the config's aliases, and its own host when the config no longer has it.
    func hostChoices(for draft: ConnectionDraft) -> [String] {
        draft.host.isEmpty || hosts.contains(draft.host) ? hosts : [draft.host] + hosts
    }

    /// A new row on the first alias no connection uses yet, else the first.
    func addConnection() {
        let used = Set(connections.map(\.host))
        connections.append(ConnectionDraft(host: hosts.first { !used.contains($0) } ?? hosts.first ?? ""))
    }

    func removeConnection(_ id: UUID) { connections.removeAll { $0.id == id } }

    /// What stops Save, first row first: a connection without a name or a host, two with one name, a new password
    /// connection without a password.
    var connectionIssue: String? {
        var names = Set<String>()
        for draft in connections {
            let name = draft.connection.name
            if name.isEmpty { return "Name every SSH connection." }
            if draft.host.isEmpty { return "Choose a host for \(name). ~/.ssh/config names none." }
            if !names.insert(name.lowercased()).inserted { return "Two SSH connections are called \(name)." }
            if draft.auth == .password, draft.password.isEmpty, !draft.hasSavedPassword { return "Enter the password for \(name)." }
        }
        return nil
    }
}

#if DEBUG
extension ProjectSheetModel {
    func seedProjects(_ values: [JiraProjectRef]) { projects = values; loading = false; loadingError = nil }
    func seedHosts(_ values: [String]) { hosts = values }
}
#endif
