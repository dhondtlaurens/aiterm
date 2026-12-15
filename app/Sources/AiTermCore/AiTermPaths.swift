import Foundation

/// The one place that knows where AiTerm keeps its files.
/// Both the app and the daemon supervisor read these, so a change here cannot leave the hook
/// installer and the daemon using different endpoints, or the log and the socket in different folders.
public enum AiTermPaths {
    /// AiTerm's folder in `home`'s Application Support: state, the helper's socket and log, and the
    /// small files the status-line shim reads. The shim spells the same path in shell
    /// (`StatusLineShimTests` pins that it does).
    public static func supportDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/AiTerm")
    }

    /// Private per-session adapter bundles prepared before launching a harness (`SessionBundle`).
    /// Both status-line shims validate `AITERM_STATUSLINE_ORIGINAL_FILE` against this directory.
    public static func sessionsDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appendingPathComponent("sessions")
    }

    /// The delivery check's verdicts (`daemon/tools/delivery_check.py`), which the helper reads on
    /// every delivery (`delivery.POLICY_PATH`) and Settings › Agents on every card.
    public static func deliveryPolicyURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appendingPathComponent("delivery-policy.json")
    }

    /// The command of the user's own status line for `agent`, which its shim runs: one file per agent,
    /// so installing one agent's shim never touches another's record. Claude's keeps the name it had.
    public static func statusLineOriginalURL(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                             agent: AgentKind) -> URL {
        supportDirectory(home: home).appendingPathComponent(agent.harness.statusLineOriginalFilename)
    }

    /// The last usage readings, which the footer starts from after a restart (`UsageCache`).
    public static func usageCacheURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appendingPathComponent("usage.json")
    }

    /// Each task's history, one file per task (`TaskHistoryFile`).
    public static func historyDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appendingPathComponent("history")
    }

    public static var socketPath: String { supportDirectory().appendingPathComponent("aitermd.sock").path }
    public static var daemonLogURL: URL { supportDirectory().appendingPathComponent("aitermd.log") }

    /// Where a downloaded update is unpacked and verified, and where the replaced app waits until
    /// the new one launches. Caches, because every file in it is disposable: launch deletes it.
    public static var updatesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.laurensdhondt.aiterm/Updates")
    }
}
