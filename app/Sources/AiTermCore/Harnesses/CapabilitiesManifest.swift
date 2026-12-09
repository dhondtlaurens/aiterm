import Foundation

/// Runtime view of `compat/capabilities.json` (bundled at `Contents/Resources/compat/capabilities.json`).
/// Each harness's support tier and runtime capability flags derive from its cells:
///
/// - `support`: `.full` iff `launch.worker`, `worker.reply`, `delivery.paste`, and `delivery.submit`
///   are all supported (`native` or `derived`), else `.basic`;
/// - `messagingChecked`: `delivery.paste` and `delivery.submit` both supported;
/// - `supportsOperator`: `launch.operator` supported;
/// - `supportsUsageResets`: `usage.resets` supported;
/// - `supportsWorkerReply`: `worker.reply` supported;
/// - `supportsErrorState`: `state.error` supported.
///
/// Missing or malformed policy:
/// - Malformed JSON (or unreadable file when present) always fails closed (`.empty`: all capabilities
///   unsupported, logged).
/// - Missing file inside a `.app` bundle fails closed (`.empty`, logged).
/// - Missing file outside a `.app` bundle (`swift test` / `swift run`) falls back to `.fallback`,
///   which `SupportTierTests` pins equal to the repository's `compat/capabilities.json`.
public struct CapabilitiesManifest: Equatable, Sendable {
    public static let launchWorker = "launch.worker"
    public static let workerReply = "worker.reply"
    public static let deliveryPaste = "delivery.paste"
    public static let deliverySubmit = "delivery.submit"
    public static let launchOperator = "launch.operator"
    public static let usageResets = "usage.resets"
    public static let stateError = "state.error"

    /// Supported capabilities per agent (`native` or `derived`).
    public let supported: [AgentKind: Set<String>]

    public init(supported: [AgentKind: Set<String>]) {
        self.supported = supported
    }

    /// Fail-closed manifest: no agent claims any capability.
    public static let empty = CapabilitiesManifest(supported: [:])

    /// Compiled-in defaults for unbundled runs (`swift test` / `swift run`), pinned equal to
    /// `compat/capabilities.json` by `SupportTierTests`.
    public static let fallback = CapabilitiesManifest(supported: [
        .claude: [launchWorker, workerReply, deliveryPaste, deliverySubmit, launchOperator, stateError],
        .codex: [launchWorker, workerReply, deliveryPaste, deliverySubmit, launchOperator, usageResets],
        .agy: [launchWorker, workerReply, deliveryPaste, deliverySubmit],
        .pi: [],
    ])

    /// Immutable runtime manifest loaded once at startup.
    public static let active: CapabilitiesManifest = bundled()

    public func supports(_ agent: AgentKind, _ capability: String) -> Bool {
        supported[agent]?.contains(capability) ?? false
    }

    public func supportTier(for agent: AgentKind) -> SupportTier {
        let required = [Self.launchWorker, Self.workerReply, Self.deliveryPaste, Self.deliverySubmit]
        return required.allSatisfy { supports(agent, $0) } ? .full : .basic
    }

    public func messagingChecked(for agent: AgentKind) -> Bool {
        supports(agent, Self.deliveryPaste) && supports(agent, Self.deliverySubmit)
    }

    public func supportsOperator(for agent: AgentKind) -> Bool {
        supports(agent, Self.launchOperator)
    }

    public func supportsUsageResets(for agent: AgentKind) -> Bool {
        supports(agent, Self.usageResets)
    }

    public func supportsWorkerReply(for agent: AgentKind) -> Bool {
        supports(agent, Self.workerReply)
    }

    public func supportsErrorState(for agent: AgentKind) -> Bool {
        supports(agent, Self.stateError)
    }

    /// Decodes `compat/capabilities.json`. Returns `nil` when malformed or missing required structure.
    public static func decode(_ data: Data) -> CapabilitiesManifest? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let capabilities = root["capabilities"] as? [String: Any] else { return nil }
        var supported: [AgentKind: Set<String>] = [:]
        for agent in AgentKind.allCases {
            guard let cells = capabilities[agent.rawValue] as? [String: Any] else { return nil }
            var caps: Set<String> = []
            for (capability, rawCell) in cells {
                guard let cell = rawCell as? [String: Any], let support = cell["support"] as? String else { return nil }
                switch support {
                case "native", "derived": caps.insert(capability)
                case "unsupported": break
                default: return nil
                }
            }
            supported[agent] = caps
        }
        return CapabilitiesManifest(supported: supported)
    }

    /// Loads `compat/capabilities.json` from `resourceURL`, applying the missing/malformed policy.
    public static func bundled(resourceURL: URL? = Bundle.main.resourceURL,
                               bundleURL: URL = Bundle.main.bundleURL) -> CapabilitiesManifest {
        let inAppBundle = bundleURL.pathExtension == "app"
        let url = resourceURL?.appendingPathComponent("compat/capabilities.json")
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            if inAppBundle {
                Log.harness.error("Missing bundled compat/capabilities.json; failing closed to basic support")
                return .empty
            }
            return .fallback
        }
        guard let data = try? Data(contentsOf: url), let manifest = decode(data) else {
            Log.harness.error("Malformed compat/capabilities.json at \(url.path, privacy: .public); failing closed to basic support")
            return .empty
        }
        return manifest
    }
}
